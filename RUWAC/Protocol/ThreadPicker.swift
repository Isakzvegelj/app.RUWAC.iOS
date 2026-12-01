import Foundation

extension ThreadProvider {
    var title: String { self == .codex ? "Codex" : "Claude Code" }
    var windowTitle: String { "\(title) Resume" }
    var arguments: [String] {
        switch self {
        case .codex: ["codex", "resume", "--all"]
        case .claude: ["claude", "--resume"]
        }
    }
}

struct ThreadPickerResult: Decodable {
    let pane: String
    let window: String
    let pid: Int
}

enum ThreadPickerError: LocalizedError, Equatable {
    case sessionChanged, uncertain, unknownRoute

    var errorDescription: String? {
        switch self {
        case .unknownRoute: "Couldn’t identify the RUWAC socket. Set the socket in the saved host and review again."
        case .sessionChanged: "The reviewed session is unavailable. Refresh the session list."
        case .uncertain: "The host may have opened a picker. Check the session’s windows before trying again."
        }
    }
}
