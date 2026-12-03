import Foundation
import Testing
@testable import RUWAC

struct RuwacProtocolTests {
    @Test func pngHandoffBindsTheExactBinaryPayloadAndReceipt() throws {
        let source = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP478DwHwAFwAI/Ko64jQAAAABJRU5ErkJggg=="))
        let image = PanePNG(bytes: source, sha256: "c3ec764cf81143674982800a03cd0d67764e37632c7de139da4a6e38be2e57a4", width: 1, height: 1)
        let host = SavedHost(name: "Fixture", hostname: "node.example", username: "fixture")
        let target = TerminalJob(session: "session_" + String(repeating: "1", count: 32),
                                 window: "window_" + String(repeating: "2", count: 32),
                                 pane: "pane_" + String(repeating: "3", count: 32),
                                 pid: 40, started: 1, phase: "running", ended: false,
                                 foreground: .init(pid: 123, command: "codex"))
        let review = PaneImageReview(host: host, agent: .init(process: target, foregroundPID: 123, provider: .codex),
                                     image: image)
        let directory = "/tmp/ruwac-ios-1234567890"
        let upload = try PaneImageUpload(review: review, directory: directory)
        let frame = try upload.framed(with: image)
        let headerSize = frame.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        let header = try #require(JSONSerialization.jsonObject(with: Data(frame.dropFirst(4).prefix(headerSize)))
                                  as? [String: Any])
        #expect(header["id"] as? String == upload.id)
        #expect(header["foreground_pid"] as? Int == 123)
        #expect(header["pane"] as? String == target.pane)
        #expect(header["sha256"] as? String == image.sha256)
        #expect(Data(frame.dropFirst(4 + headerSize)) == image.bytes)
        #expect(throws: PaneImageError.staging) { try PaneImageUpload(review: review, directory: directory + "/..") }

        let fields: [String: Any] = [
            "pane": target.pane, "path": directory + "/" + String(repeating: "a", count: 32) + ".png",
            "sha256": image.sha256, "bytes": image.bytes.count, "width": 1, "height": 1,
            "file_mode": 0o600, "directory_mode": 0o700, "queued": true, "draft_attachment_observed": true,
            "submitted": false, "consumed": false, "adapter": "codex",
        ]
        func receipt(_ values: [String: Any]) throws -> PaneImageReceipt {
            try JSONDecoder().decode(PaneImageReceipt.self, from: JSONSerialization.data(withJSONObject: values))
        }
        try receipt(fields).verify(upload: upload, provider: .codex)
        for (key, value) in [("sha256", "wrong"), ("path", "/tmp/other.png"), ("consumed", true),
                             ("directory_mode", 0o755), ("width", 2), ("adapter", "claude")] as [(String, Any)] {
            var different = fields
            different[key] = value
            let invalid = try receipt(different)
            #expect(throws: WireError.invalidReply) { try invalid.verify(upload: upload, provider: .codex) }
        }
        var onlyQueued = fields
        onlyQueued["draft_attachment_observed"] = false
        let queued = try receipt(onlyQueued)
        try queued.verify(upload: upload, provider: .codex)
        #expect(!queued.observed)
    }

    @Test func framingUsesBytesAndRejectsInvalidFrames() throws {
        let utf8 = Data("界".utf8)
        let frame = try ProtocolFrame.encode(utf8)
        #expect(frame == Data([0, 0, 0, 3, 0xE7, 0x95, 0x8C]))
        #expect(try ProtocolFrame.decode(frame) == utf8)
        let invalid: [Data] = [
            Data([0, 0, 0, 0]), Data([0, 16, 0, 1]), Data([0, 0, 0, 3, 0xE7]),
            Data([0, 0, 0, 1, 0x20, 0x20]), Data([0, 0, 0, 1, 0xFF]),
        ]
        for frame in invalid {
            #expect(throws: WireError.invalidFrame) { try ProtocolFrame.decode(frame) }
        }
    }

    @Test func dashboardPagesAcrossSessionsAndRejectsChangedMembership() async throws {
        for changed in [false, true] {
            let client = RuwacClient(transport: ReplyStub { query in
                #expect(query["method"] as? String == "job.list")
                let params = try #require(query["params"] as? [String: Int])
                let offset = try #require(params["offset"])
                #expect(params == ["offset": offset, "limit": 32])
                let suffix = String(repeating: offset == 0 ? "1" : "2", count: 32)
                let membership = offset == 1 && changed ? "changed" : "original"
                let next = offset == 0 ? "1" : "null"
                return #"""
                {"version":0,"id":"REQUEST","result":{"jobs":[{"pane":"pane_\#(suffix)",
                 "window":"window_\#(suffix)","session":"session_\#(suffix)","window_name":"Build",
                 "session_name":"Station \#(offset)","pane_ended":false,"foreground":{"pid":42,"command":"codex"}}],
                 "total":2,"offset":\#(offset),"next_offset":\#(next),"membership":"\#(membership)"}}
                """#
            })
            if changed {
                await #expect(throws: DashboardError.inventoryChanged) { try await client.dashboardJobs() }
            } else {
                let jobs = try await client.dashboardJobs()
                #expect(jobs.count == 2)
                #expect(jobs.map(\.provider) == ["Codex", "Codex"])
                let host = SavedHost(name: "Work machine", hostname: "build.test", username: "tester")
                #expect(jobs.filter { $0.matches("station 1", on: host) }.map(\.sessionName) == ["Station 1"])
                #expect(jobs.filter { $0.matches("machine cOdEx 1", on: host) }.map(\.sessionName) == ["Station 1"])
                #expect(jobs.filter { $0.matches("machine pane_111", on: host) }.map(\.sessionName) == ["Station 0"])
                #expect(jobs.filter { $0.matches("222", on: host) }.map(\.sessionName) == ["Station 1"])
                #expect(jobs.filter { $0.matches("build.test unknown", on: host) }.isEmpty)
                #expect(jobs.allSatisfy { $0.matches(" \t", on: host) })
                #expect(Set(jobs.map(\.session)).count == 2)
            }
        }
    }

    @Test func dashboardDiscardsStaleRowsAndRestartsAtZero() async throws {
        let pages = ChangingDashboard()
        let rows = try await RuwacClient(transport: pages).dashboardJobs()
        #expect(await pages.offsets == [0, 1, 0])
        #expect(rows.map(\.sessionName) == ["Replacement"])
    }

    @Test func dashboardSelectionUsesTheListedRootAndForegroundIdentity() throws {
        let row = DashboardJob(pane: "p", window: "w", session: "s", sessionName: "Station", windowName: "Build",
                               pid: 40, started: 1, ended: false, command: nil, foreground: .init(pid: 41, command: "agent-é"))
        func job(pane: String = "p", pid: Int = 40, started: UInt64 = 1, foreground: Int = 41,
                 command: String = "agent-é") -> TerminalJob {
            TerminalJob(session: "s", window: "w", pane: pane, pid: pid, started: started, phase: "running",
                        ended: false, foreground: .init(pid: foreground, command: command))
        }
        try row.verifySelection(job())
        for replacement in [job(pane: "other"), job(pid: 42), job(started: 2), job(foreground: 42),
                            job(command: "agent-e\u{301}")] {
            #expect(throws: DashboardError.selectionChanged) { try row.verifySelection(replacement) }
        }
        let legacy = DashboardJob(pane: "p", window: "w", session: "s", sessionName: "Station", windowName: "Build",
                                  pid: nil, started: nil, ended: false, command: "codex", foreground: nil)
        try legacy.verifySelection(job(command: "codex"))
        #expect(throws: DashboardError.selectionChanged) { try legacy.verifySelection(job(command: "sh")) }
    }

    @Test func dashboardExplainsWhenInventoryExceedsCapacity() async {
        let client = RuwacClient(transport: ReplyStub { _ in
            #"{"version":0,"id":"REQUEST","result":{"jobs":[],"total":129,"offset":0,"membership":"large"}}"#
        })
        await #expect(throws: DashboardError.capacityExceeded) { try await client.dashboardJobs() }
    }

    @Test func bundledFixturePreservesWindowOrderingAndEndedHistory() async throws {
        let client = RuwacClient(transport: FixtureTransport(delay: .zero))
        let sessions = try await client.sessions()
        #expect(sessions.map(\.name) == ["Workshop", "Archived session"])

        let workshop = try #require(sessions.first)
        let work = try await client.inventory(in: workshop)
        #expect(work.map(\.name) == ["Build log", "Shell"])
        #expect(work.map { $0.panes.count } == [2, 1])
        let livePane = try #require(work.first?.panes.first)
        let live = try await client.snapshot(of: livePane)
        #expect(live.text.contains("ž 界 é"))
        #expect(!live.ended)
        let styled = try await client.snapshot(of: livePane, format: .ansi)
        #expect(styled.format == .ansi)
        #expect(TerminalOutput(styled.text, format: styled.format).plainText == live.text + "\n")

        let archived = try #require(sessions.last)
        let history = try await client.inventory(in: archived)
        let endedPane = try #require(history.first?.panes.first)
        #expect(endedPane.ended)
        let ended = try await client.snapshot(of: endedPane, format: .ansi)
        #expect(ended.format == .plain)
        #expect(ended.ended && ended.text.contains("Process exited"))
        #expect(try await RuwacClient(transport: FixtureTransport(host: .empty, delay: .zero)).sessions().isEmpty)
    }

    @Test func threadPickerUsesTheReviewedSessionAndFixedProviderArguments() async throws {
        let session = RuwacSession(id: "session_" + String(repeating: "1", count: 32), name: "work")
        let window = "window_" + String(repeating: "2", count: 32)
        let pane = "pane_" + String(repeating: "3", count: 32)
        for provider in ThreadProvider.allCases {
            let operation = UUID()
            let client = RuwacClient(transport: ReplyStub { query in
                if query["method"] as? String == "session.list" {
                    return #"{"version":0,"id":"REQUEST","result":[{"id":"\#(session.id)","name":"work"}]}"#
                }
                if query["method"] as? String == "job.query" {
                    #expect((query["params"] as? [String: String]) == ["pane": pane])
                    return #"{"version":0,"id":"REQUEST","result":{"session":"\#(session.id)","pane":"\#(pane)","window":"\#(window)","pid":77,"phase":"running","pane_ended":false}}"#
                }
                #expect(query["method"] as? String == "window.create")
                #expect(query["idempotency_key"] as? String == operation.uuidString)
                let params = try #require(query["params"] as? [String: Any])
                #expect(params["session"] as? String == session.id)
                #expect(params["argv"] as? [String] == (provider == .codex ? ["codex", "resume", "--all"] : ["claude", "--resume"]))
                return #"{"version":0,"id":"REQUEST","result":{"pane":"\#(pane)","window":"\#(window)","pid":77}}"#
            })
            let target = try await client.openThreadPicker(provider, in: session, operation: operation)
            #expect(target == RuwacPane(id: pane, window: window, ended: false))
        }
    }

    @Test func threadPickerReportsUncertainWhenCreatedWindowCannotBeVerified() async {
        let session = RuwacSession(id: "session_" + String(repeating: "1", count: 32), name: "work")
        let window = "window_" + String(repeating: "2", count: 32)
        let pane = "pane_" + String(repeating: "3", count: 32)
        for reply in [
            #"{"session":"different","pane":"\#(pane)","window":"\#(window)","pid":77,"phase":"running","pane_ended":false}"#,
            #"{"session":"\#(session.id)","pane":"\#(pane)","window":"\#(window)","pid":78,"phase":"running","pane_ended":false}"#,
            "null"
        ] {
            let client = RuwacClient(transport: ReplyStub { query in
                switch query["method"] as? String {
                case "session.list":
                    return #"{"version":0,"id":"REQUEST","result":[{"id":"\#(session.id)","name":"work"}]}"#
                case "window.create":
                    return #"{"version":0,"id":"REQUEST","result":{"pane":"\#(pane)","window":"\#(window)","pid":77}}"#
                default:
                    #expect(query["method"] as? String == "job.query")
                    return #"{"version":0,"id":"REQUEST","result":\#(reply)}"#
                }
            })
            await #expect(throws: ThreadPickerError.uncertain) {
                try await client.openThreadPicker(.claude, in: session, operation: UUID())
            }
        }
    }

    @Test func threadPickerStopsWhenReviewedSessionDisappears() async {
        let client = RuwacClient(transport: ReplyStub { query in
            #expect(query["method"] as? String == "session.list")
            return #"{"version":0,"id":"REQUEST","result":[]}"#
        })
        await #expect(throws: ThreadPickerError.sessionChanged) {
            try await client.openThreadPicker(.codex, in: .init(id: "old", name: "work"), operation: UUID())
        }
    }

    @Test func errorReplyPreservesStaleTargetCode() async throws {
        let client = RuwacClient(transport: FixtureTransport(delay: .zero))
        let session = RuwacSession(id: "session_00000000000000000000000000000000", name: "Missing")
        await #expect(throws: RPCError(code: "STALE_ID", message: "Fixture target does not exist")) {
            try await client.inventory(in: session)
        }
    }

    @Test func rejectsMismatchedOrAmbiguousReplies() async throws {
        let replies = [
            #"{"version":0,"id":"wrong","result":[]}"#,
            #"{"version":1,"id":"REQUEST","result":[]}"#,
            #"{"version":0,"id":"REQUEST","result":[],"error":null}"#,
            #"{"version":0,"id":"REQUEST"}"#,
        ]
        for reply in replies {
            let client = RuwacClient(transport: ReplyStub { _ in reply })
            await #expect(throws: WireError.invalidReply) { try await client.sessions() }
        }
    }

    @Test func sendsExplicitNonSizingCaptureAndRejectsWrongPane() async throws {
        let pane = RuwacPane(id: "pane_11111111111111111111111111111111", window: "window_1", ended: false)
        let client = RuwacClient(transport: ReplyStub { query in
            #expect(query["method"] as? String == "pane.capture")
            let params = try #require(query["params"] as? [String: Any])
            #expect(Set(params.keys) == ["pane", "lines", "buffer"])
            #expect(params["pane"] as? String == pane.id)
            #expect(params["lines"] as? Int == 200)
            #expect(params["buffer"] as? String == "active")
            return #"{"version":0,"id":"REQUEST","result":{"pane":"pane_2","text":"Wrong pane","ended":false}}"#
        })
        await #expect(throws: WireError.invalidReply) { try await client.snapshot(of: pane) }
    }

    @Test func unsupportedAnsiSelectorFallsBackToTheSameRead() async throws {
        let pane = RuwacPane(id: "pane_1", window: "window_1", ended: false)
        let requests = CaptureRequests()
        let client = RuwacClient(transport: requests)
        let snapshot = try await client.snapshot(of: pane, format: .ansi)
        #expect(snapshot.text == "Legacy capture")
        #expect(snapshot.format == nil)

        let queries = await requests.queries
        #expect(queries.map(\.method) == [.capture, .capture])
        #expect(queries.map(\.params.pane) == [pane.id, pane.id])
        #expect(queries.map(\.params.lines) == [200, 200])
        #expect(queries.map(\.params.buffer) == ["active", "active"])
        #expect(queries.map(\.params.format) == [.ansi, nil])
    }

    @Test func ansiCaptureStillRejectsAWrongPaneOrUnexpectedFormat() async {
        let pane = RuwacPane(id: "pane_1", window: "window_1", ended: false)
        for (id, format) in [("pane_2", "ansi"), (pane.id, "html")] {
            let client = RuwacClient(transport: ReplyStub { _ in
                #"{"version":0,"id":"REQUEST","result":{"pane":"\#(id)","text":"Wrong reply","ended":false,"format":"\#(format)"}}"#
            })
            await #expect(throws: WireError.invalidReply) {
                try await client.snapshot(of: pane, format: .ansi)
            }
        }
    }
}

private actor ChangingDashboard: RuwacTransport {
    private(set) var offsets: [Int] = []

    func exchange(_ request: Data) throws -> Data {
        let query = try JSONDecoder().decode(RuwacRequest.self, from: ProtocolFrame.decode(request))
        let offset = try #require(query.params.offset)
        offsets.append(offset)
        let first = offsets.count == 1
        let suffix = String(repeating: first ? "1" : "2", count: 32)
        let page = #"""
        {"version":0,"id":"\#(query.id)","result":{"jobs":[{"pane":"pane_\#(suffix)",
        "window":"window_\#(suffix)","session":"session_\#(suffix)","window_name":"Build",
        "session_name":"\#(first ? "Removed" : "Replacement")","pane_ended":false}],
        "total":\#(first ? 2 : 1),"offset":\#(offset),"next_offset":\#(first ? "1" : "null"),
        "membership":"\#(first ? "before" : "after")"}}
        """#
        return try ProtocolFrame.encode(Data(page.utf8))
    }
}

private actor CaptureRequests: RuwacTransport {
    private(set) var queries: [RuwacRequest] = []

    func exchange(_ request: Data) throws -> Data {
        let query = try JSONDecoder().decode(RuwacRequest.self, from: ProtocolFrame.decode(request))
        queries.append(query)
        let body = query.params.format == .ansi
            ? #""error":{"code":"INVALID_PARAMS","message":"Unexpected format"}"#
            : #""result":{"pane":"pane_1","text":"Legacy capture","ended":false}"#
        return try ProtocolFrame.encode(Data(#"{"version":0,"id":"\#(query.id)",\#(body)}"#.utf8))
    }
}

private struct ReplyStub: RuwacTransport {
    var reply: @Sendable ([String: Any]) throws -> String

    func exchange(_ request: Data) async throws -> Data {
        let payload = try ProtocolFrame.decode(request)
        let requestObject = try #require(JSONSerialization.jsonObject(with: payload) as? [String: Any])
        let id = try #require(requestObject["id"] as? String)
        let response = try reply(requestObject).replacingOccurrences(of: "REQUEST", with: id)
        return try ProtocolFrame.encode(Data(response.utf8))
    }
}

extension RuwacProtocolTests {
    @Test(.timeLimit(.minutes(1)))
    func silentSubscriptionStillRequestsOutputAndCancelsTheListener() async throws {
        let (events, remote) = AsyncStream<UInt64>.makeStream()
        let subscription = OutputSubscription(checkInterval: .milliseconds(20)) { observed in
            for await revision in events { observed(revision) }
        }
        defer { subscription.cancel() }
        var updates = subscription.refreshes.makeAsyncIterator()
        #expect(try await updates.next() == .connectivityCheck)
        remote.yield(7)
        var receivedRevision = false
        while let update = try await updates.next() {
            if update == .revision(7) {
                receivedRevision = true
                break
            }
        }
        #expect(receivedRevision)
        subscription.cancel()
        for try await _ in subscription.refreshes {}
        if case .terminated = remote.yield(8) {} else { Issue.record("The cancelled listener still accepts revisions.") }
    }

    @Test func outputEventsRequireACorrelatedAcknowledgmentAndIncreasingRevisions() throws {
        var decoder = OutputEventDecoder(requestID: "subscription")
        let wrongAck = #"{"version":0,"id":"wrong","result":{"subscribed":true,"revision":4}}"#
        #expect(throws: WireError.invalidReply) { try decoder.receive(Data(wrongAck.utf8)) }
        let unaccepted = #"{"version":0,"id":"subscription","result":{"subscribed":false,"revision":4}}"#
        #expect(throws: WireError.invalidReply) { try decoder.receive(Data(unaccepted.utf8)) }
        let ack = #"{"version":0,"id":"subscription","result":{"subscribed":true,"revision":4}}"#
        #expect(try decoder.receive(Data(ack.utf8)) == 4)
        let duplicate = #"{"version":0,"event":"state.changed","revision":4}"#
        #expect(try decoder.receive(Data(duplicate.utf8)) == nil)
        let update = #"{"version":0,"event":"state.changed","revision":7}"#
        #expect(try decoder.receive(Data(update.utf8)) == 7)
        #expect(throws: WireError.invalidReply) { try decoder.receive(Data(duplicate.utf8)) }
        let incompatible = #"{"version":1,"event":"state.changed","revision":8}"#
        #expect(throws: WireError.invalidReply) { try decoder.receive(Data(incompatible.utf8)) }
        #expect(decoder.revision == 7)
    }

    @Test(.timeLimit(.minutes(1)))
    func disconnectedEventsKeepProvidingPollingRefreshes() async throws {
        let subscription = OutputSubscription { _ in throw WireError.invalidFrame }
        defer { subscription.cancel() }
        var schedule = OutputRefreshSchedule(subscription, eventDelay: .zero, pollingInterval: .milliseconds(10))
        let clock = ContinuousClock()
        let start = clock.now
        try await schedule.wait()
        try await schedule.wait()
        #expect(start.duration(to: clock.now) >= .milliseconds(20))
    }
}
