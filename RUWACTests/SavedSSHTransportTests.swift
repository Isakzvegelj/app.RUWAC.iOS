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

    func testPaneRoutePreservesExactLinuxSocketBytesAndLegacyBehavior() throws {
        let path = "/run/user/1000/ruwac/e\u{301}.sock "
        XCTAssertEqual(Array(try SavedSSHTransport.paneSocket(from: Data((path + "\0").utf8)).utf8), Array(path.utf8))
        let status = #"{"version":0,"result":{"machine":{"route_for_new_sessions":"/run/ruwac/2.sock"}}}"#
        XCTAssertEqual(try SavedSSHTransport.paneSocket(from: Data(status.utf8)), "/run/ruwac/2.sock")
        XCTAssertEqual(try SavedSSHTransport.paneSocket(from: Data(#"{"version":0,"result":{}}"#.utf8)), "")
        for invalid in ["\0", "relative\0", "/tmp/bad\n\0", "/" + String(repeating: "x", count: 107) + "\0"] {
            XCTAssertThrowsError(try SavedSSHTransport.paneSocket(from: Data(invalid.utf8)))
        }
    }

    func testPickerReviewAuthenticatesAndKeepsTheExactDaemonAndSession() async throws {
        let fixture = try Fixture.read()
        let original = fixture.host()
        let connection = SavedSSHTransport(host: original, credential: .password(fixture.password))
        let sessions = try await RuwacClient(transport: connection).sessions()
        let session = try XCTUnwrap(sessions.first)
        let review = try await ReviewedThreadPicker(provider: .claude, session: session, connection: connection)
        var edited = original
        edited.socket = "/tmp/replacement.sock"
        XCTAssertEqual(review.route.socket, original.socket)
        XCTAssertEqual(review.session, session)
        XCTAssertEqual(review.provider, .claude)
        XCTAssertThrowsError(try connection.pickerTransport(on: edited))
        edited = original
        edited.username = "other"
        XCTAssertThrowsError(try connection.pickerTransport(on: edited))
        edited = original
        edited.socket = ""
        XCTAssertThrowsError(try connection.pickerTransport(on: edited))
        do {
            _ = try await ReviewedThreadPicker(provider: .codex,
                session: RuwacSession(id: "session_" + String(repeating: "9", count: 32), name: "Gone"),
                connection: connection)
            XCTFail("Reviewed a missing session")
        } catch let error as ThreadPickerError {
            XCTAssertEqual(error, .sessionChanged)
        }
        let wrong = SavedSSHTransport(host: original, credential: .password(fixture.password + "-incorrect"))
        do {
            _ = try await ReviewedThreadPicker(provider: .codex, session: session, connection: wrong)
            XCTFail("An invalid password produced an actionable review")
        } catch let error as SavedSSHError {
            XCTAssertEqual(error, .authentication)
        }
    }

    func testCustomSocketIsShellQuoted() {
        let host = SavedHost(
            name: "Test", hostname: "node.example", username: "test",
            executable: "/fixture/ruwac", socket: "/tmp/one's socket"
        )
        let transport = SavedSSHTransport(host: host, credential: .password("fixture-only"))
        XCTAssertEqual(transport.command, #"exec '/fixture/ruwac' --socket '/tmp/one'\''s socket' request"#)
    }

    func testCodexAndClaudeThreadMetadataAndExactResumeAgainstLoopbackSSH() async throws {
        let fixture = try Fixture.read()
        let transport = SavedSSHTransport(host: fixture.host(username: "threads"), credential: .password(fixture.password))
        let threads = SavedThreadClient(transport: transport)
        let first = try await threads.search(provider: .codex, query: "Page fixture", offset: 0, includeInternal: false)
        XCTAssertEqual(first.threads.count, 100)
        let next = try XCTUnwrap(first.nextOffset)
        let second = try await threads.search(provider: .codex, query: "Page fixture", offset: next, includeInternal: false)
        XCTAssertEqual(second.threads.count, 1)
        XCTAssertNil(second.nextOffset)
        let hidden = try await threads.search(provider: .codex, query: "Internal fixture", offset: 0, includeInternal: false)
        XCTAssertTrue(hidden.threads.isEmpty)
        let reviews = try await threads.search(provider: .codex, query: "Internal fixture", offset: 0, includeInternal: true)
        let review = try XCTUnwrap(reviews.threads.first)
        XCTAssertTrue(review.internalReview)
        XCTAssertFalse(review.canResume)
        let direct = try await transport.exchangeThreads(.init(action: .resume, provider: .codex,
            threadID: review.id, folder: review.folder, executable: "/fixture/ruwac", socket: "/fixture/socket path"))
        let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: direct) as? [String: Any])
        XCTAssertEqual((envelope["error"] as? [String: String])?["code"], "INTERNAL")

        let duplicates = try await threads.search(provider: .claude, query: "duplicate", offset: 0, includeInternal: false)
        XCTAssertEqual(duplicates.threads.count, 1)
        XCTAssertFalse(try XCTUnwrap(duplicates.threads.first).canResume)
        let nested = try await threads.search(provider: .claude, query: "Nested fixture", offset: 0, includeInternal: false)
        XCTAssertTrue(nested.threads.isEmpty)

        for provider in ThreadProvider.allCases {
            let page = try await threads.search(provider: provider, query: "\(provider.name) fixture", offset: 0, includeInternal: false)
            let thread = try XCTUnwrap(page.threads.first)
            XCTAssertTrue(thread.canResume)
            XCTAssertTrue(thread.folder.hasSuffix("Project O'Neil & team"))
            XCTAssertEqual(thread.archived, provider == .codex)
            let changedFolder = try await transport.exchangeThreads(.init(action: .resume, provider: provider,
                threadID: thread.id, folder: thread.folder + " changed", executable: "/fixture/ruwac",
                socket: "/fixture/socket path"))
            let refused = try XCTUnwrap(JSONSerialization.jsonObject(with: changedFolder) as? [String: Any])
            XCTAssertEqual((refused["error"] as? [String: String])?["code"], "FOLDER")
            let created = try await threads.resume(thread, provider: provider)
            XCTAssertTrue(created.created)
            let reuse = try await threads.resume(thread, provider: provider)
            XCTAssertFalse(reuse.created)
            XCTAssertEqual(reuse.sessionID, created.sessionID)
            XCTAssertEqual(reuse.paneID, created.paneID)
            let client = RuwacClient(transport: transport)
            let sessions = try await client.sessions()
            XCTAssertTrue(sessions.contains { $0.id == "session_" + String(repeating: "e", count: 32) })
            let session = try XCTUnwrap(sessions.first { $0.id == reuse.sessionID })
            let windows = try await client.inventory(in: session)
            XCTAssertEqual(windows.flatMap(\.panes).first?.id, created.paneID)
        }
    }

    func testLostThreadResumeReplyDoesNotResendTheLaunch() async throws {
        let fixture = try Fixture.read()
        let transport = SavedSSHTransport(host: fixture.host(username: "threads-loss"), credential: .password(fixture.password))
        let threads = SavedThreadClient(transport: transport)
        let page = try await threads.search(provider: .claude, query: "Claude fixture", offset: 0, includeInternal: false)
        let thread = try XCTUnwrap(page.threads.first)
        do {
            _ = try await threads.resume(thread, provider: .claude)
            XCTFail("The missing response must not be reported as a successful resume")
        } catch let error as SavedSSHError {
            XCTAssertEqual(error, .remoteFailure)
        }
        let sessions = try await RuwacClient(transport: transport).sessions()
        XCTAssertEqual(sessions.filter { $0.name == "claude-" + thread.id }.count, 1)
    }

    func testPickerTransportRejectsUnreviewedCommandsBeforeSSH() async throws {
        let host = SavedHost(name: "Test", hostname: "127.0.0.1", port: 1, username: "test",
                             fingerprint: "SHA256:" + String(repeating: "A", count: 43))
        let session = "session_" + String(repeating: "1", count: 32)
        let provider = ThreadProvider.codex
        let valid = RuwacRequest.Parameters(session: session, name: provider.windowTitle, argv: provider.arguments)
        var changed = valid
        changed.argv = ["codex", "exec"]
        for (enabled, params) in [(false, valid), (true, changed)] {
            let transport = SavedSSHTransport(host: host, credential: .password("fixture"), allowsThreadPicker: enabled)
            let request = RuwacRequest(version: 0, id: UUID().uuidString, method: .openPicker,
                                       params: params, operation: UUID().uuidString)
            do {
                _ = try await transport.exchange(ProtocolFrame.encode(JSONEncoder().encode(request)))
                XCTFail("Unreviewed provider command was accepted")
            } catch let error as SavedSSHError {
                XCTAssertEqual(error, .remoteFailure)
            }
        }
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
