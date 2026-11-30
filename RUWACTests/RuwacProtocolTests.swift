import Foundation
import Testing
@testable import RUWAC

struct RuwacProtocolTests {
    @Test func importedPhotoSurvivesTemporaryFileRemovalAndRejectsOversizeInput() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let source = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP478DwHwAFwAI/Ko64jQAAAABJRU5ErkJggg=="))
        try source.write(to: url)
        let imported = try PanePNG.fromTemporaryFile(url)
        try FileManager.default.removeItem(at: url)
        #expect(imported.bytes == (try PanePNG.normalize(source)).bytes)
        #expect(imported.width == 1 && imported.height == 1)

        try source.write(to: url)
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: UInt64(PanePNG.sourceLimit + 1))
        try file.close()
        #expect(throws: PaneImageError.imageLimit) { try PanePNG.fromTemporaryFile(url) }
    }

    @Test func pngHandoffBindsTheExactBinaryPayloadAndReceipt() throws {
        let source = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP478DwHwAFwAI/Ko64jQAAAABJRU5ErkJggg=="))
        let image = try PanePNG.normalize(source)
        #expect(image.width == 1 && image.height == 1)
        #expect(image.sha256.count == 64)
        #expect(throws: PaneImageError.invalidImage) { try PanePNG.normalize(Data("text".utf8)) }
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
