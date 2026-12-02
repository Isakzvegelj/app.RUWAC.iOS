import Foundation

struct TerminalJob: Decodable, Equatable, Sendable {
    struct Foreground: Decodable, Hashable, Sendable {
        let pid: Int
        let command: String
        var cwd: String?

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.pid == rhs.pid && lhs.command.utf8.elementsEqual(rhs.command.utf8)
                && lhs.cwd.map { Data($0.utf8) } == rhs.cwd.map { Data($0.utf8) }
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(pid)
            hasher.combine(Data(command.utf8))
            hasher.combine(cwd.map { Data($0.utf8) })
        }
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

    func verifyInputTarget(_ current: Self) throws {
        guard acceptsInput, current.acceptsInput, sameProcess(as: current), foreground == current.foreground else {
            throw TerminalInputError.targetChanged
        }
    }

    func sameProcess(as other: Self) -> Bool {
        session == other.session && window == other.window && pane == other.pane &&
        pid == other.pid && started == other.started
    }
}

enum TerminalInput: Equatable, Sendable {
    case text(String, sendEnter: Bool = true), key(TerminalKey)

    var draft: String? {
        if case .text(let text, _) = self { return text }
        return nil
    }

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
        // A leading combining scalar can be part of the same Character as the final "~".
        let bytes = text.utf8
        let prefix = pasteStart.utf8
        let suffix = pasteEnd.utf8
        guard bytes.count >= prefix.count + suffix.count,
              bytes.starts(with: prefix), bytes.reversed().starts(with: suffix.reversed()) else { return false }
        let body = String(decoding: bytes.dropFirst(prefix.count).dropLast(suffix.count), as: UTF8.self)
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
    case n = "n"
    case help = "?"
    case ctrlC = "CtrlC"
    case ctrlS = "CtrlS"

    var label: String {
        switch self {
        case .ctrlC: "Ctrl+C"
        case .ctrlS: "Ctrl+S"
        default: rawValue
        }
    }

    var id: String { rawValue }

    var escapeSequence: String? {
        switch self {
        case .left: "\u{1B}[D"
        case .right: "\u{1B}[C"
        case .shiftLeft: "\u{1B}[1;2D"
        case .ctrlS: "\u{13}"
        case .n, .help: rawValue
        default: nil
        }
    }
}

enum TerminalInputError: LocalizedError, Equatable {
    case targetChanged, processReplaced, invalidDraft, pickerChanged, pasteQueuedWithoutEnter, deliveryUncertain

    var errorDescription: String? {
        switch self {
        case .targetChanged: "The terminal or its foreground process changed. Reconnect and verify the target."
        case .processReplaced: "This pane’s process was replaced. Go back and choose the terminal again."
        case .invalidDraft: "Enter plain text under 32 KiB. Only tabs and line breaks are allowed as control characters."
        case .pickerChanged: "The picker changed. Refresh output and choose again."
        case .pasteQueuedWithoutEnter: "The terminal queued the paste. Enter was withheld because the app couldn’t verify the target again. Check the draft before sending more input."
        case .deliveryUncertain: "Input may have reached the terminal. Check the output before sending anything else."
        }
    }
}

extension TerminalInputError {
    var requiresDraftInspection: Bool {
        switch self {
        case .targetChanged, .processReplaced, .invalidDraft, .pickerChanged: false
        default: true
        }
    }
}
