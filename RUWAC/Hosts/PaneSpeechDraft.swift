import Foundation
import Observation

enum PaneSpeechText {
    static func append(_ transcript: String, to draft: String) throws -> String {
        let words = transcript.split { character in
            character.isWhitespace || String(character).containsISOControl
        }.joined(separator: " ")
        guard !words.isEmpty else { return draft }
        let separator = draft.isEmpty || draft.last?.isWhitespace == true ? "" : " "
        let result = draft + separator + words
        guard TerminalInput.bracketed(result) != nil else { throw TerminalInputError.invalidDraft }
        return result
    }
}

/// Each window keeps its own unaccepted transcripts in memory.
@MainActor
@Observable
final class PaneTranscripts {
    private struct Key: Hashable {
        let host: SavedHost
        let socketBytes: Data
        let executableBytes: Data
        let session: String
        let window: String
        let pane: String
        let pid: Int
        let started: UInt64
        let foregroundPID: Int
        let commandBytes: Data

        init?(host: SavedHost, job: TerminalJob) {
            guard job.acceptsInput, let pid = job.pid, let started = job.started, let foreground = job.foreground else { return nil }
            self.host = host
            socketBytes = Data(host.socket.utf8)
            executableBytes = Data(host.executable.utf8)
            session = job.session
            window = job.window
            pane = job.pane
            self.pid = pid
            self.started = started
            foregroundPID = foreground.pid
            commandBytes = Data(foreground.command.utf8)
        }
    }

    static func verifyTarget(host: SavedHost, reviewed: TerminalJob, current: TerminalJob) throws {
        guard let original = Key(host: host, job: reviewed), original == Key(host: host, job: current),
              reviewed == current else { throw TerminalInputError.targetChanged }
    }

    private var values: [Key: String] = [:]

    func save(_ transcript: String, host: SavedHost, job: TerminalJob) {
        guard let key = Key(host: host, job: job) else { return }
        values[key] = transcript.isEmpty ? nil : transcript
    }

    /// A nil result keeps the live recognizer and its transcript on the same target.
    func restoredTranscript(host: SavedHost, previous: TerminalJob?, current: TerminalJob,
                            pending: String) -> String? {
        if let previous {
            guard Key(host: host, job: previous) != Key(host: host, job: current) else { return nil }
            save(pending, host: host, job: previous)
        }
        return transcript(host: host, job: current)
    }

    func transcript(host: SavedHost, job: TerminalJob) -> String {
        guard let key = Key(host: host, job: job) else { return "" }
        return values[key] ?? ""
    }
}
