import Foundation
import Testing
@testable import RUWAC

struct SocketCatalogTests {
    @Test func byteDistinctSocketNeedsReviewAndSurvivesPersistence() throws {
        let saved = SavedHost(name: "Node", hostname: "node", username: "user", socket: "/tmp/é")
        var changed = saved
        changed.socket = "/tmp/e\u{301}"
        #expect(saved != changed)
        #expect(Set([saved, changed]).count == 2)

        let plan = try HostImportPlan(incoming: [changed], existing: [saved])
        #expect(plan.skipped == 0 && plan.corrections.count == 1)
        let correction = try #require(plan.corrections.first)
        let bytes = try #require(correction.socketByteDifference)
        #expect(bytes.saved.hasSuffix("2F C3 A9"))
        #expect(bytes.incoming.hasSuffix("2F 65 CC 81"))
        #expect(throws: HostCatalogError.self) { try plan.applying(to: [saved], approveCorrections: false) }
        let approved = try #require(plan.applying(to: [saved], approveCorrections: true).first)
        #expect(approved.id == saved.id)
        let data = try JSONEncoder().encode(approved)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let path = try #require(json["socket"] as? String)
        #expect(Array(path.utf8) == Array(changed.socket.utf8))
        let restored = try JSONDecoder().decode(SavedHost.self, from: data)
        #expect(restored == changed)
        #expect(try HostImportPlan(incoming: [restored], existing: [changed]).skipped == 1)
    }
}
