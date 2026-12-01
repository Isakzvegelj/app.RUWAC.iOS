import Foundation

enum RegressionError: Error { case unexpectedMethod, inputAccepted }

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

func checkReviewedInput() async throws {
    let directory = URL(fileURLWithPath: CommandLine.arguments[3])
    let original = try Data(contentsOf: directory.appendingPathComponent("before.json"))
    let reviewed = try JSONDecoder().decode(TerminalJob.self, from: original)
    let session = RuwacSession(id: reviewed.session, name: "fixture")
    let pane = RuwacPane(id: reviewed.pane, window: reviewed.window, ended: false)
    let client = RuwacClient(transport: FixtureCLI(binary: URL(fileURLWithPath: CommandLine.arguments[1]), socket: CommandLine.arguments[2]))
    do {
        try await client.submit(.key(.enter), to: reviewed, session: session, pane: pane)
        throw RegressionError.inputAccepted
    } catch TerminalInputError.targetChanged {}
    guard !FileManager.default.fileExists(atPath: directory.appendingPathComponent("received").path) else {
        throw RegressionError.inputAccepted
    }
    let fresh = try await client.terminalJob(session: session, pane: pane)
    guard fresh.foreground?.cwd != nil, fresh.foreground != reviewed.foreground else { throw RegressionError.unexpectedMethod }
    try await client.submit(.key(.enter), to: fresh, session: session, pane: pane)
}

try await checkReviewedInput()
