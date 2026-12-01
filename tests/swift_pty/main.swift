import Foundation

// Only the SSH hop is replaced. Framing, correlation, target checks and submission run in RuwacClient.
struct FixtureCLI: RuwacTransport {
    let binary: URL
    let socket: String

    func exchange(_ frame: Data) throws -> Data {
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = binary
        process.arguments = ["--socket", socket, "request"]
        process.standardInput = input
        process.standardOutput = output
        let request = try ProtocolFrame.decode(frame)
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: request)
        try input.fileHandleForWriting.close()
        let payload = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        return try ProtocolFrame.encode(payload)
    }
}

enum FixtureError: Error { case missingSetup, wrongInventory, wrongOutput, unexpectedDispatch, replacedProcess }

func exerciseClient() async throws {
    let env = ProcessInfo.processInfo.environment
    guard let binary = env["RUWAC_FIXTURE_BINARY"], let socket = env["RUWAC_FIXTURE_SOCKET"] else {
        throw FixtureError.missingSetup
    }
    let client = RuwacClient(transport: FixtureCLI(binary: URL(fileURLWithPath: binary), socket: socket))
    let sessions = try await client.sessions()
    guard sessions.count == 2,
          let chosen = sessions.first(where: { $0.name == "Reviewed" }),
          let other = sessions.first(where: { $0.name == "Other" }) else { throw FixtureError.wrongInventory }

    func terminal(in session: RuwacSession) async throws -> RuwacPane {
        let panes = try await client.inventory(in: session).flatMap(\.panes)
        guard panes.count == 1, let pane = panes.first, !pane.ended else { throw FixtureError.wrongInventory }
        return pane
    }
    let pane = try await terminal(in: chosen)
    let otherPane = try await terminal(in: other)
    let snapshot = try await client.snapshot(of: pane, format: .ansi)
    guard snapshot.text.contains("READY Reviewed"), !snapshot.ended else { throw FixtureError.wrongOutput }
    let reviewed = try await client.terminalJob(session: chosen, pane: pane)
    do {
        try await client.submit(.key(.enter), to: reviewed, session: other, pane: otherPane)
        throw FixtureError.unexpectedDispatch
    } catch TerminalInputError.targetChanged {}

    try await client.submit(.text("界 e\u{301}\nsecond line"), to: reviewed, session: chosen, pane: pane)
    try await client.submit(.key(.left), to: reviewed, session: chosen, pane: pane)
    #if VERIFY_SEPARATE_PASTE
    guard let path = env["RUWAC_REVIEWED_RECEIPT"] else { throw FixtureError.missingSetup }
    try await client.submit(.text("separate draft", sendEnter: false), to: reviewed, session: chosen, pane: pane)
    let beforeEnter = Data("\u{1B}[200~界 e\u{301}\nsecond line\u{1B}[201~\r\u{1B}[D\u{1B}[200~separate draft\u{1B}[201~".utf8)
    let deadline = ContinuousClock.now + .seconds(5)
    while try Data(contentsOf: URL(fileURLWithPath: path)) != beforeEnter {
        guard ContinuousClock.now < deadline else { throw FixtureError.unexpectedDispatch }
        try await Task.sleep(for: .milliseconds(25))
    }
    try await client.submit(.key(.enter), to: reviewed, session: chosen, pane: pane)
    #endif
    let current = try await client.terminalJob(session: chosen, pane: pane)
    guard current == reviewed else { throw FixtureError.replacedProcess }
}

try await exerciseClient()
