import Foundation

struct DashboardJob: Decodable, Hashable, Identifiable {
    let pane: String
    let window: String
    let session: String
    let sessionName: String
    let windowName: String
    let pid: Int?
    let started: UInt64?
    let ended: Bool
    let command: String?
    let foreground: TerminalJob.Foreground?

    var id: String { pane }
    var processName: String { foreground?.command ?? command ?? "" }
    var provider: String? {
        guard !ended else { return nil }
        switch processName.lowercased() {
        case "codex": return "Codex"
        case "claude": return "Claude Code"
        default: return nil
        }
    }

    var validRoute: Bool {
        pane.wholeMatch(of: /pane_[0-9a-fA-F]{32}/) != nil
            && window.wholeMatch(of: /window_[0-9a-fA-F]{32}/) != nil
            && session.wholeMatch(of: /session_[0-9a-fA-F]{32}/) != nil
    }

    func verifySelection(_ current: TerminalJob) throws {
        guard session == current.session, window == current.window, pane == current.pane,
              ended == current.ended, pid == nil || pid == current.pid,
              started == nil || started == current.started else { throw DashboardError.selectionChanged }
        if let foreground {
            guard let fresh = current.foreground, foreground == fresh,
                  foreground.command.utf8.elementsEqual(fresh.command.utf8) else { throw DashboardError.selectionChanged }
        } else if provider != nil, let fresh = current.foreground,
                  !processName.utf8.elementsEqual(fresh.command.utf8) {
            throw DashboardError.selectionChanged
        }
    }

    func matches(_ search: String, on host: SavedHost) -> Bool {
        let terms = search.split(whereSeparator: \.isWhitespace)
        let fields = [provider ?? "", processName, host.name, host.hostname, windowName, sessionName]
        return terms.allSatisfy { term in
            fields.contains { $0.localizedCaseInsensitiveContains(term) }
                || ((terms.count == 1 || term.lowercased().hasPrefix("pane_"))
                    && pane.localizedCaseInsensitiveContains(term))
        }
    }

    enum CodingKeys: String, CodingKey {
        case pane, window, session, command, foreground, pid
        case started = "started_ms"
        case windowName = "window_name"
        case sessionName = "session_name"
        case ended = "pane_ended"
    }
}

struct DashboardPage: Decodable {
    static let size = 32
    static let capacity = 128
    let jobs: [DashboardJob]
    let total: Int
    let offset: Int
    let nextOffset: Int?
    let membership: String

    enum CodingKeys: String, CodingKey {
        case jobs, total, offset, membership
        case nextOffset = "next_offset"
    }
}

enum DashboardError: LocalizedError, Equatable {
    case inventoryChanged
    case capacityExceeded
    case selectionChanged

    var errorDescription: String? {
        switch self {
        case .selectionChanged: "This dashboard row changed. Return to Agents and Panes and refresh before opening it."
        case .inventoryChanged: "The pane inventory changed during both reads. Refresh the dashboard."
        case .capacityExceeded: "This dashboard supports up to \(DashboardPage.capacity) panes. Open a session to browse its panes."
        }
    }
}
