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

enum DashboardCheckError: Error { case setup, inventory, route, replaced }

func check() async throws {
    let args = CommandLine.arguments
    guard args.count == 3 else { throw DashboardCheckError.setup }
    let client = RuwacClient(transport: FixtureCLI(binary: URL(fileURLWithPath: args[1]), socket: args[2]))
    let rows = try await client.dashboardJobs()
    let sessions = try await client.sessions()
    guard sessions.count == 2, rows.count == 2, Set(rows.map(\.session)) == Set(sessions.map(\.id)) else {
        throw DashboardCheckError.inventory
    }

    func verify(_ row: DashboardJob, in session: RuwacSession) async throws {
        let pane = RuwacPane(id: row.pane, window: row.window, ended: row.ended)
        let current = try await client.terminalJob(session: session, pane: pane)
        guard row.pid != nil, row.started != nil, row.foreground != nil else { throw DashboardCheckError.route }
        try row.verifySelection(current)
    }

    for row in rows {
        guard let session = sessions.first(where: { $0.id == row.session }) else { throw DashboardCheckError.route }
        try await verify(row, in: session)
    }
    #if DASHBOARD_PICKER
    guard let selected = sessions.first(where: { $0.name == "Station one" }) else { throw DashboardCheckError.route }
    for provider in [ThreadProvider.codex, .claude] {
        let opened = try await client.openThreadPicker(provider, in: selected, operation: UUID())
        let updated = try await client.dashboardJobs()
        guard let picker = updated.first(where: { $0.pane == opened.id }), picker.session == selected.id,
              picker.window == opened.window, picker.windowName == provider.windowTitle,
              !rows.contains(where: { $0.pane == picker.pane }) else { throw DashboardCheckError.route }
        try await verify(picker, in: selected)
        for previous in rows {
            guard let fresh = updated.first(where: { $0.pane == previous.pane }), fresh.pid == previous.pid,
                  fresh.started == previous.started, fresh.session == previous.session else { throw DashboardCheckError.replaced }
        }
    }
    #endif
}
try await check()
