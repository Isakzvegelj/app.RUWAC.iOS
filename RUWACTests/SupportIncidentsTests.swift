import Foundation
import XCTest
@testable import RUWAC

final class SupportIncidentsTests: XCTestCase {
    @MainActor
    func testStoresOnlyRecentUniqueSanitizedSystemReports() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "SupportIncidents.json")
        let history = SupportIncidents(file: file)
        let entries = (1...14).map {
            SupportIncident(kind: .crash, reportDate: Date(timeIntervalSince1970: TimeInterval($0)),
                            applicationVersion: "0.2.17")
        }
        let hang = SupportIncident(kind: .hang, reportDate: Date(timeIntervalSince1970: 20),
                                   applicationVersion: "unsupported\napproved data only")
        history.record(entries + [hang, hang])
        XCTAssertEqual(history.recent.count, 12)
        XCTAssertEqual(history.recent.first?.kind, .hang)
        XCTAssertEqual(history.recent.first?.applicationVersion, "Unknown")
        XCTAssertEqual(history.recent.last, entries[3])
        XCTAssertEqual(SupportIncidents(file: file).recent, history.recent)
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("approved data"))
    }
}
