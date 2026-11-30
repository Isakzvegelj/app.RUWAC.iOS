import Foundation

enum ThreadProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case codex, claude

    var id: Self { self }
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
    case sessionChanged, threadChanged, unavailable, uncertain

    var errorDescription: String? {
        switch self {
        case .sessionChanged: "The reviewed session is unavailable. Refresh the session list."
        case .threadChanged: "The saved thread or its folder changed. Reload the list and review it again."
        case .unavailable: "The provider’s thread list is unavailable. You can still open its terminal picker."
        case .uncertain: "The host may have opened a picker. Check the session’s windows before trying again."
        }
    }
}
