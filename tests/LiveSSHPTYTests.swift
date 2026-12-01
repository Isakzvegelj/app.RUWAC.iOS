import Foundation
import XCTest
@testable import RUWAC

final class LiveSSHPTYTests: XCTestCase {
    private struct Fixture: Decodable {
        let port: Int
        let password: String
        let fingerprint: String
    }

    private struct Identity: Equatable {
        let session: String
        let window: String
        let pane: String
        let pid: Int
        let started: UInt64
    }

    func testFreshSSHConnectionFindsBothOriginalDaemonPTYs() async throws {
        let manifest = try XCTUnwrap(ProcessInfo.processInfo.environment["RUWAC_SSH_FIXTURE"])
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(manifest.utf8))
        let host = SavedHost(name: "Disposable daemon", hostname: "127.0.0.1", port: fixture.port,
                             username: "live-pty", fingerprint: fixture.fingerprint,
                             executable: "/fixture/ruwac", socket: "/fixture/socket path")
        func discover() async throws -> [String: Identity] {
            let client = RuwacClient(transport: SavedSSHTransport(host: host, credential: .password(fixture.password)))
            let sessions = try await client.sessions()
            XCTAssertEqual(Set(sessions.map(\.name)), ["Existing PTY A", "Existing PTY B"])
            var found: [String: Identity] = [:]
            for session in sessions {
                let windows = try await client.inventory(in: session)
                XCTAssertEqual(windows.count, 1)
                let window = try XCTUnwrap(windows.first)
                XCTAssertEqual(window.panes.count, 1)
                let pane = try XCTUnwrap(window.panes.first)
                let job = try await client.terminalJob(session: session, pane: pane)
                let snapshot = try await client.snapshot(of: pane, format: .ansi)
                let marker = session.name == "Existing PTY A" ? "RUWAC_PTY_A_READY" : "RUWAC_PTY_B_READY"
                XCTAssertTrue(snapshot.text.contains(marker))
                XCTAssertFalse(snapshot.ended)
                found[session.name] = Identity(session: session.id, window: window.id, pane: pane.id, pid: try XCTUnwrap(job.pid),
                                               started: try XCTUnwrap(job.started))
            }
            return found
        }
        let first = try await discover()
        let next = try await discover()
        XCTAssertEqual(first, next)
        XCTAssertEqual(Set(next.values.map(\.pid)).count, 2)
    }
}
