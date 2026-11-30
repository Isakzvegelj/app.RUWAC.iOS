import Foundation
import XCTest
@testable import RUWAC

final class SavedSSHTransportTests: XCTestCase {
    func testDeviceKeyAndReplyValidationAgainstLoopbackSSH() async throws {
        let fixture = try Fixture.read()
        let key = try XCTUnwrap(Data(base64Encoded: fixture.clientSeed))
        let credential = try SSHCredential.phoneKey(.init(ed25519Key: .init(rawRepresentation: key)))
        let host = fixture.host()
        let client = RuwacClient(transport: SavedSSHTransport(host: host, credential: credential))
        let sessions = try await client.sessions()
        XCTAssertEqual(sessions.map(\.name), ["SSH fixture session"])

        for (username, expected) in [
            ("wrong-id", WireError.invalidReply as any Error),
            ("oversized", SavedSSHError.invalidReply as any Error),
        ] {
            let transport = SavedSSHTransport(host: fixture.host(username: username), credential: .password(fixture.password))
            do {
                _ = try await RuwacClient(transport: transport).sessions()
                XCTFail("An invalid SSH reply was accepted")
            } catch let error as WireError {
                XCTAssertEqual(error, expected as? WireError)
            } catch let error as SavedSSHError {
                XCTAssertEqual(error, expected as? SavedSSHError)
            }
        }
    }

    func testWindowAndPaneInventoryAgainstLoopbackSSH() async throws {
        let fixture = try Fixture.read()
        let client = RuwacClient(transport: SavedSSHTransport(host: fixture.host(), credential: .password(fixture.password)))
        let sessions = try await client.sessions()
        let session = try XCTUnwrap(sessions.first)
        let windows = try await client.inventory(in: session)
        XCTAssertEqual(windows.map(\.name), ["SSH build window", "SSH shell window"])
        XCTAssertEqual(windows.map { $0.panes.map(\.id) }, [
            ["pane_" + String(repeating: "1", count: 32), "pane_" + String(repeating: "2", count: 32)],
            ["pane_" + String(repeating: "3", count: 32)],
        ])
        XCTAssertEqual(windows.map { $0.panes.map(\.ended) }, [[true, false], [false]])

        let stale = RuwacSession(id: "session_" + String(repeating: "9", count: 32), name: "Removed session")
        do {
            _ = try await client.inventory(in: stale)
            XCTFail("A removed session returned an inventory")
        } catch let error as RPCError {
            XCTAssertEqual(error.code, "STALE_ID")
        }
    }

    func testPaneCaptureValidatesOutputAndSupportsLegacyPlainReply() async throws {
        let fixture = try Fixture.read()
        let window = "window_" + String(repeating: "1", count: 32)
        let ended = RuwacPane(id: "pane_" + String(repeating: "1", count: 32), window: window, ended: true)
        let live = RuwacPane(id: "pane_" + String(repeating: "2", count: 32), window: window, ended: false)

        let normal = RuwacClient(transport: SavedSSHTransport(host: fixture.host(), credential: .password(fixture.password)))
        let snapshot = try await normal.snapshot(of: ended, format: .ansi)
        XCTAssertTrue(snapshot.ended)
        XCTAssertEqual(snapshot.format, .ansi)
        XCTAssertEqual(TerminalOutput(snapshot.text, format: snapshot.format).plainText, "SSH saved pane output")

        let oldHost = SavedSSHTransport(host: fixture.host(username: "legacy"), credential: .password(fixture.password))
        let fallback = try await RuwacClient(transport: oldHost).snapshot(of: live, format: .ansi)
        XCTAssertFalse(fallback.ended)
        XCTAssertEqual(fallback.format, .plain)
        XCTAssertEqual(fallback.text, "SSH running pane output")

        let wrong = SavedSSHTransport(host: fixture.host(username: "wrong-pane"), credential: .password(fixture.password))
        do {
            _ = try await RuwacClient(transport: wrong).snapshot(of: live, format: .ansi)
            XCTFail("A reply for another pane was accepted")
        } catch let error as WireError {
            XCTAssertEqual(error, .invalidReply)
        }

        let removed = RuwacPane(id: "pane_" + String(repeating: "9", count: 32), window: window, ended: false)
        do {
            _ = try await normal.snapshot(of: removed, format: .ansi)
            XCTFail("A removed pane returned output")
        } catch let error as RPCError {
            XCTAssertEqual(error.code, "STALE_ID")
        }
    }

    func testSavedTransportRejectsOutOfScopeRuwacRequests() async throws {
        let host = SavedHost(
            name: "Test", hostname: "127.0.0.1", port: 1, username: "test",
            fingerprint: "SHA256:" + String(repeating: "A", count: 43)
        )
        let transport = SavedSSHTransport(host: host, credential: .password("fixture-only"))
        let session = "session_" + String(repeating: "1", count: 32)
        let pane = "pane_" + String(repeating: "1", count: 32)
        let cases: [(RuwacRequest.Method, RuwacRequest.Parameters)] = [
            (.capture, .init(pane: pane, lines: 200)),
            (.capture, .init(pane: pane, lines: 201, buffer: "active")),
            (.capture, .init(pane: pane, lines: 200, buffer: "primary")),
            (.capture, .init(session: session, pane: pane, lines: 200, buffer: "active")),
            (.capture, .init(pane: "other", lines: 200, buffer: "active")),
            (.sessions, .init(session: session)),
            (.windows, .init()),
            (.windows, .init(session: "other")),
            (.panes, .init(session: session, pane: "other")),
            (.sendKey, .init(pane: pane, key: "Enter")),
            (.job, .init(pane: pane, text: "unexpected")),
        ]
        for (method, parameters) in cases {
            let query = RuwacRequest(version: 0, id: UUID().uuidString, method: method, params: parameters)
            let frame = try ProtocolFrame.encode(JSONEncoder().encode(query))
            do {
                _ = try await transport.exchange(frame)
                XCTFail("Saved SSH accepted an unsupported \(method.rawValue) request")
            } catch let error as SavedSSHError {
                XCTAssertEqual(error, .remoteFailure)
            }
        }
    }

    func testInputChecksForegroundAndNeverContinuesAfterAnUncertainPaste() async throws {
        let fixture = try Fixture.read()
        let session = RuwacSession(id: "session_" + String(repeating: "1", count: 32), name: "Fixture")
        let pane = RuwacPane(id: "pane_" + String(repeating: "2", count: 32),
                             window: "window_" + String(repeating: "1", count: 32), ended: false)
        let text = "plain ž\nsecond line"
        XCTAssertNotNil(TerminalInput.bracketed(text))
        let combining = try XCTUnwrap(TerminalInput.bracketed("\u{0301} ž\nsecond line"))
        XCTAssertTrue(TerminalInput.isBracketed(combining))
        XCTAssertNil(TerminalInput.bracketed("bad\u{1B}[201~"))
        XCTAssertNil(TerminalInput.bracketed(String(repeating: "é", count: 16_385)))
        for (username, expected) in [
            ("changed-target", TerminalInputError.targetChanged),
            ("lost-paste", .deliveryUncertain),
        ] {
            let client = RuwacClient(transport: SavedSSHTransport(host: fixture.host(username: username),
                credential: .password(fixture.password), allowsTerminalInput: true))
            let target = try await client.terminalJob(session: session, pane: pane)
            do {
                try await client.submit(.text(text), to: target, session: session, pane: pane)
                XCTFail("The input should have stopped")
            } catch let error as TerminalInputError {
                XCTAssertEqual(error, expected)
            }
            let snapshot = try await client.snapshot(of: pane)
            XCTAssertTrue(snapshot.text.contains("Enter receipts 0"))
        }
        let client = RuwacClient(transport: SavedSSHTransport(host: fixture.host(username: "interactive"),
            credential: .password(fixture.password), allowsTerminalInput: true))
        let target = try await client.terminalJob(session: session, pane: pane)
        try await client.submit(.key(.shiftLeft), to: target, session: session, pane: pane)
        try await client.submit(.key(.enter), to: target, session: session, pane: pane)
        let snapshot = try await client.snapshot(of: pane)
        XCTAssertTrue(snapshot.text.contains("Enter receipts 1"))
    }

    func testPinnedConnectionStaysScopedAcrossExecRequests() async throws {
        let fixture = try Fixture.read()
        let host = fixture.host(username: "connection-scope")
        let transport = SavedSSHTransport(host: host, credential: .password(fixture.password))
        let client = RuwacClient(transport: transport)

        let first = try await client.sessions()
        XCTAssertEqual(first.count, 1)
        let session = try XCTUnwrap(first.first)
        XCTAssertNotNil(UUID(uuidString: session.name))
        let inventory = try await client.inventory(in: session)
        XCTAssertEqual(inventory.count, 2)

        let stale = RuwacSession(id: "session_" + String(repeating: "9", count: 32), name: "Removed session")
        do {
            _ = try await client.inventory(in: stale)
            XCTFail("An unavailable session returned inventory")
        } catch let error as RPCError {
            XCTAssertEqual(error.code, "STALE_ID")
        }
        let afterError = try await client.sessions()
        XCTAssertEqual(afterError, first)

        let otherConnection = RuwacClient(
            transport: SavedSSHTransport(host: host, credential: .password(fixture.password))
        )
        let next = try await otherConnection.sessions()
        XCTAssertEqual(next.map(\.id), first.map(\.id))
        XCTAssertNotEqual(next.map(\.name), first.map(\.name))

        transport.disconnect()
        do {
            _ = try await client.sessions()
            XCTFail("A disconnected transport reopened without a new sign-in")
        } catch let error as SavedSSHError {
            XCTAssertEqual(error, .connection)
        }
    }

    @MainActor
    func testConnectionAccessComparesTheCompleteSavedBookmark() throws {
        let host = SavedHost(name: "Test", hostname: "node.example", username: "test")
        let transport = SavedSSHTransport(host: host, credential: .password("fixture-only"))
        let access = SavedHostAccess()
        access.remember(transport)
        XCTAssertTrue(access.current(for: host) === transport)

        var other = host
        other.username = "other"
        XCTAssertNil(access.current(for: other))
        other = host
        other.socket = "/tmp/second.sock"
        XCTAssertNil(access.current(for: other))
        other = host
        other.fingerprint = "SHA256:" + String(repeating: "A", count: 43)
        XCTAssertNil(access.current(for: other))

        access.forget(transport, after: SavedSSHError.remoteFailure)
        XCTAssertTrue(access.current(for: host) === transport)
        access.forget(transport, after: SavedSSHError.connection)
        XCTAssertNil(access.current(for: host))
    }

    func testCustomSocketIsShellQuoted() {
        let host = SavedHost(
            name: "Test", hostname: "node.example", username: "test",
            executable: "/fixture/ruwac", socket: "/tmp/one's socket"
        )
        let transport = SavedSSHTransport(host: host, credential: .password("fixture-only"))
        XCTAssertEqual(transport.command, #"exec '/fixture/ruwac' --socket '/tmp/one'\''s socket' request"#)
    }

    private struct Fixture: Decodable {
        let port: Int
        let fingerprint: String
        let password: String
        let clientSeed: String

        static func read() throws -> Self {
            guard let raw = ProcessInfo.processInfo.environment["RUWAC_SSH_FIXTURE"] else {
                throw XCTSkip("Start the isolated SSH fixture to run the transport acceptance test.")
            }
            return try JSONDecoder().decode(Self.self, from: Data(raw.utf8))
        }

        func host(username: String = "fixture") -> SavedHost {
            SavedHost(
                name: "Fixture", hostname: "127.0.0.1", port: port, username: username, fingerprint: fingerprint,
                executable: "/fixture/ruwac", socket: "/fixture/socket path"
            )
        }
    }
}
