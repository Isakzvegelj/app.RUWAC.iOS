import Foundation
import XCTest
@testable import RUWAC

final class LiveSSHPasteTests: XCTestCase {
    private struct Fixture: Decodable {
        let port: Int
        let password: String
        let fingerprint: String
    }

    func testSeparateEnterReachesOnlyTheReviewedPTY() async throws {
        let manifest = try XCTUnwrap(ProcessInfo.processInfo.environment["RUWAC_SSH_FIXTURE"])
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(manifest.utf8))
        let host = SavedHost(name: "Reviewed input fixture", hostname: "127.0.0.1", port: fixture.port,
                             username: "live-paste", fingerprint: fixture.fingerprint,
                             executable: "/fixture/ruwac", socket: "/fixture/socket path")
        let channel = SavedSSHTransport(host: host, credential: .password(fixture.password), allowsTerminalInput: true)
        let client = RuwacClient(transport: channel)
        let sessions = try await client.sessions()
        let first = try XCTUnwrap(sessions.first { $0.name == "Existing PTY A" })
        let second = try XCTUnwrap(sessions.first { $0.name == "Existing PTY B" })
        let windows = try await client.inventory(in: first)
        let others = try await client.inventory(in: second)
        let pane = try XCTUnwrap(windows.first?.panes.first)
        let other = try XCTUnwrap(others.first?.panes.first)
        let target = try await client.terminalJob(session: first, pane: pane)
        XCTAssertTrue(target.acceptsInput)
        try await client.submit(.text("  café 界  ", sendEnter: false), to: target, session: first, pane: pane)
        do {
            try await client.submit(.key(.enter), to: target, session: second, pane: other)
            XCTFail("An approval for PTY A allowed Enter on PTY B")
        } catch let error as TerminalInputError {
            XCTAssertEqual(error, .targetChanged)
        }
        try await client.submit(.key(.enter), to: target, session: first, pane: pane)
        let after = try await client.terminalJob(session: first, pane: pane)
        XCTAssertTrue(after.sameProcess(as: target))
    }
}
