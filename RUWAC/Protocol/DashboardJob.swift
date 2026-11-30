import Foundation

struct DashboardJob: Decodable, Identifiable {
    let pane: String
    let window: String
    let session: String
    let sessionName: String
    let windowName: String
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

    func matches(_ search: String) -> Bool {
        search.isEmpty || [provider ?? "", processName, windowName, sessionName, pane].contains {
            $0.localizedCaseInsensitiveContains(search)
        }
    }

    enum CodingKeys: String, CodingKey {
        case pane, window, session, command, foreground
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

    var errorDescription: String? {
        switch self {
        case .inventoryChanged: "The pane inventory changed during both reads. Refresh the dashboard."
        case .capacityExceeded: "This dashboard supports up to \(DashboardPage.capacity) panes. Open a session to browse its panes."
        }
    }
}
