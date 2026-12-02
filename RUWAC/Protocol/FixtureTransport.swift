import Foundation

struct FixtureTransport: RuwacTransport {
    var host: DemoHost = .workbench
    var delay: Duration = .milliseconds(300)

    func exchange(_ request: Data) async throws -> Data {
        try await Task.sleep(for: delay)
        guard host != .unavailable else { throw FixtureError.unavailable }

        let payload = try ProtocolFrame.decode(request)
        let query = try JSONDecoder().decode(RuwacRequest.self, from: payload)
        var reply: [String: Any] = ["version": 0, "id": query.id]

        switch query.method {
        case .sessions where host == .empty:
            reply["result"] = [] as [Any]
        default:
            if host == .workbench, let result = try fixtureResult(for: query) {
                reply["result"] = result
            } else {
                reply["error"] = ["code": "STALE_ID", "message": "Fixture target does not exist"]
            }
        }
        return try ProtocolFrame.encode(JSONSerialization.data(withJSONObject: reply))
    }

    private func fixtureResult(for query: RuwacRequest) throws -> Any? {
        guard let url = Bundle.main.url(forResource: "FixtureReplies", withExtension: "json"),
              let fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else {
            throw FixtureError.missingData
        }
        switch query.method {
        case .schema, .probe, .job, .sendText, .sendKey: return nil
        case .sessions: return fixture["sessions"]
        case .windows, .panes:
            guard let session = query.params.session else { return nil }
            let sessions = fixture["inventory"] as? [String: [String: Any]]
            return sessions?[session]?[query.method == .windows ? "windows" : "panes"]
        case .openPicker: return nil
        case .capture:
            guard let pane = query.params.pane,
                  let snapshots = fixture["snapshots"] as? [String: [String: Any]],
                  var snapshot = snapshots[pane] else { return nil }
            let ansiText = snapshot.removeValue(forKey: "ansiText")
            if query.params.format == .ansi, let ansiText {
                snapshot["text"] = ansiText
                snapshot["format"] = "ansi"
            }
            return snapshot
        case .jobs: return nil
        }
    }
}

private enum FixtureError: LocalizedError {
    case unavailable, missingData

    var errorDescription: String? {
        switch self {
        case .unavailable: "This demo host simulates a connection failure."
        case .missingData: "The bundled demo data could not be loaded."
        }
    }
}
