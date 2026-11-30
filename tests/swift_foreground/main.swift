import Foundation

enum RegressionError: Error { case unexpectedMethod, inputAccepted }

// Replay the observed job as the daemon's next read. Any attempted input fails the check.
struct ObservedJobTransport: RuwacTransport {
    let payload: Data

    func exchange(_ frame: Data) throws -> Data {
        let request = try JSONDecoder().decode(RuwacRequest.self, from: ProtocolFrame.decode(frame))
        guard request.method == .job, request.operation == nil else { throw RegressionError.unexpectedMethod }
        let result = try JSONSerialization.jsonObject(with: payload)
        let envelope: [String: Any] = ["version": 0, "id": request.id, "result": result]
        return try ProtocolFrame.encode(JSONSerialization.data(withJSONObject: envelope))
    }
}

func checkReviewedInput() async throws {
    let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["RUWAC_JOB_RECORDS"]!)
    let original = try Data(contentsOf: directory.appendingPathComponent("before.json"))
    let replacement = try Data(contentsOf: directory.appendingPathComponent("after.json"))
    let reviewed = try JSONDecoder().decode(TerminalJob.self, from: original)
    let session = RuwacSession(id: reviewed.session, name: "fixture")
    let pane = RuwacPane(id: reviewed.pane, window: reviewed.window, ended: false)
    let client = RuwacClient(transport: ObservedJobTransport(payload: replacement))
    do {
        try await client.submit(.key(.enter), to: reviewed, session: session, pane: pane)
        throw RegressionError.inputAccepted
    } catch TerminalInputError.targetChanged {}
}

try await checkReviewedInput()
