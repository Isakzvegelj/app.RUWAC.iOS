import Foundation
import XCTest
@testable import RUWAC

final class SavedHostPasswordTests: XCTestCase {
    private struct Fixture: Decodable {
        let port: Int
        let fingerprint: String
        let password: String
    }

    @MainActor
    func testPasswordRequiresPinnedAuthenticationAndStaysScopedToItsHost() async throws {
        guard let raw = ProcessInfo.processInfo.environment["RUWAC_SSH_FIXTURE"] else {
            throw XCTSkip("Start the isolated SSH fixture to test saved passwords.")
        }
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(raw.utf8))
        var host = SavedHost(name: "Pinned password fixture", hostname: "127.0.0.1",
                             port: fixture.port, username: "fixture", fingerprint: fixture.fingerprint,
                             executable: "/fixture/ruwac", socket: "/fixture/socket path")
        defer { try? SavedHostPassword.forget(host) }
        XCTAssertNil(try SavedHostPassword.password(for: host))

        host.fingerprint = "SHA256:" + String(repeating: "A", count: 43)
        let refused = SavedHostPassword.connection(for: host, password: fixture.password, remember: true)
        do {
            _ = try await RuwacClient(transport: refused).sessions()
            XCTFail("Accepted an unverified SSH host key")
        } catch let error as SavedSSHError {
            XCTAssertEqual(error, .changedFingerprint)
        }
        XCTAssertNil(try SavedHostPassword.password(for: host))

        host.fingerprint = fixture.fingerprint
        let unremembered = SavedHostPassword.connection(for: host, password: fixture.password, remember: false)
        _ = try await RuwacClient(transport: unremembered).sessions()
        XCTAssertNil(try SavedHostPassword.password(for: host))

        let remembered = SavedHostPassword.connection(for: host, password: fixture.password, remember: true)
        _ = try await RuwacClient(transport: remembered).sessions()
        for _ in 0..<50 where !SavedHostPassword.isSaved(for: host) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(SavedHostPassword.isSaved(for: host))
        let saved = try XCTUnwrap(SavedHostPassword.connection(for: host))
        _ = try await RuwacClient(transport: saved).sessions()

        var edited = host
        edited.socket = "/fixture/other daemon"
        XCTAssertNil(try SavedHostPassword.password(for: edited))
        try SavedHostPassword.forget(host)
        XCTAssertNil(try SavedHostPassword.password(for: host))
    }
}
