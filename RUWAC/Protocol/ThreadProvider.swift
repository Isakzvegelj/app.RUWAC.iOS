enum ThreadProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case codex, claude

    var id: String { rawValue }
    var name: String { self == .codex ? "Codex" : "Claude" }
}
