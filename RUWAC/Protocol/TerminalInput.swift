import Foundation

struct TerminalJob: Decodable, Equatable, Sendable {
    struct Foreground: Decodable, Equatable, Sendable {
        let pid: Int
        let command: String
    }

    let session: String
    let window: String
    let pane: String
    let pid: Int?
    let started: UInt64?
    let phase: String
    let ended: Bool
    let foreground: Foreground?

    enum CodingKeys: String, CodingKey {
        case session, window, pane, pid, phase, foreground
        case started = "started_ms"
        case ended = "pane_ended"
    }

    var acceptsInput: Bool {
        phase == "running" && !ended && pid ?? 0 > 0 && started ?? 0 > 0 &&
        foreground.map { $0.pid > 0 && !$0.command.isEmpty } == true
    }

    func sameProcess(as other: Self) -> Bool {
        session == other.session && window == other.window && pane == other.pane &&
        pid == other.pid && started == other.started
    }
}

enum TerminalInput: Equatable, Sendable {
    case text(String), key(TerminalKey)

    private static let pasteStart = "\u{1B}[200~"
    private static let pasteEnd = "\u{1B}[201~"

    static func bracketed(_ draft: String) -> String? {
        guard draft.utf8.count <= 32_768,
              !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              draft.unicodeScalars.allSatisfy({ scalar in
                  switch scalar.value {
                  case 9, 10: true
                  case 0...31, 127...159: false
                  default: true
                  }
              }) else { return nil }
        return pasteStart + draft + pasteEnd
    }

    static func isBracketed(_ text: String) -> Bool {
        guard text.hasPrefix(pasteStart), text.hasSuffix(pasteEnd),
              text.utf8.count >= pasteStart.utf8.count + pasteEnd.utf8.count else { return false }
        let body = String(text.dropFirst(pasteStart.count).dropLast(pasteEnd.count))
        return bracketed(body) == text
    }
}

enum TerminalKey: String, CaseIterable, Identifiable, Sendable {
    case enter = "Enter"
    case tab = "Tab"
    case escape = "Escape"
    case up = "Up"
    case down = "Down"
    case left = "Left"
    case right = "Right"
    case shiftLeft = "Shift+Left"

    var id: String { rawValue }

    var escapeSequence: String? {
        switch self {
        case .left: "\u{1B}[D"
        case .right: "\u{1B}[C"
        case .shiftLeft: "\u{1B}[1;2D"
        default: nil
        }
    }
}

enum TerminalInputError: LocalizedError, Equatable {
    case targetChanged, invalidDraft, deliveryUncertain

    var errorDescription: String? {
        switch self {
        case .targetChanged: "The terminal or its foreground process changed. Reconnect and verify the target."
        case .invalidDraft: "Enter plain text under 32 KiB. Only tabs and line breaks are allowed as control characters."
        case .deliveryUncertain: "Input may have reached the terminal. Check the output before sending anything else."
        }
    }
}
