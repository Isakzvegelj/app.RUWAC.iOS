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
    guard args.count == 4 else { throw DashboardCheckError.setup }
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
    guard let selected = sessions.first(where: { $0.name == "Station one" }),
          let original = rows.first(where: { $0.session == selected.id }),
          original.foreground?.command != "sleep" else { throw DashboardCheckError.route }
    let trigger = try FileHandle(forWritingTo: URL(fileURLWithPath: args[3]))
    try trigger.write(contentsOf: Data("switch\n".utf8))
    try trigger.close()
    let pane = RuwacPane(id: original.pane, window: original.window, ended: false)
    let deadline = ContinuousClock.now + .seconds(5)
    while true {
        let changed = try await client.terminalJob(session: selected, pane: pane)
        if changed.foreground?.command == "sleep" {
            guard changed.pid == original.pid, changed.started == original.started,
                  changed.foreground?.pid == original.foreground?.pid else { throw DashboardCheckError.replaced }
            do {
                try original.verifySelection(changed)
                throw DashboardCheckError.replaced
            } catch DashboardError.selectionChanged {}
            break
        }
        guard ContinuousClock.now < deadline else { throw DashboardCheckError.route }
        try await Task.sleep(for: .milliseconds(25))
    }
    let refreshed = try await client.dashboardJobs()
    guard let replacement = refreshed.first(where: { $0.pane == original.pane }) else { throw DashboardCheckError.route }
    try await verify(replacement, in: selected)
    #if DASHBOARD_PICKER
    for provider in [ThreadProvider.codex, .claude] {
        let opened = try await client.openThreadPicker(provider, in: selected, operation: UUID())
        let label = provider == .codex ? "Codex" : "Claude Code"
        let deadline = ContinuousClock.now + .seconds(5)
        var updated = try await client.dashboardJobs()
        while !updated.contains(where: { $0.pane == opened.id && $0.provider == label }) {
            guard ContinuousClock.now < deadline else {
                let names = updated.map { "\($0.windowName) [\($0.processName)]" }.joined(separator: ", ")
                throw NSError(domain: "Picker inventory: " + names, code: 1)
            }
            try await Task.sleep(for: .milliseconds(25))
            updated = try await client.dashboardJobs()
        }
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
