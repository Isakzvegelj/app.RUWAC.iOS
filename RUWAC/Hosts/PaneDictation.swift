import AVFoundation
import Foundation
import Observation
import Speech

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

        init?(host: SavedHost, job: TerminalJob) {
            guard let pid = job.pid, let started = job.started, job.acceptsInput else { return nil }
            self.host = host
            socketBytes = Data(host.socket.utf8)
            executableBytes = Data(host.executable.utf8)
            session = job.session
            window = job.window
            pane = job.pane
            self.pid = pid
            self.started = started
        }
    }

    private var values: [Key: String] = [:]

    func save(_ transcript: String, host: SavedHost, job: TerminalJob) {
        guard let key = Key(host: host, job: job) else { return }
        values[key] = transcript.isEmpty ? nil : transcript
    }

    func transcript(host: SavedHost, job: TerminalJob) -> String {
        guard let key = Key(host: host, job: job) else { return "" }
        return values[key] ?? ""
    }
}

@MainActor
@Observable
final class PaneDictation {
    enum Phase: Equatable {
        case idle, authorizing, recording, finishing
    }

    private(set) var phase = Phase.idle
    private(set) var transcript: String
    private(set) var issue: String?

    @ObservationIgnored private var attempt: UUID?
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var recognizer: SFSpeechRecognizer?
    @ObservationIgnored private var recognition: SFSpeechRecognitionTask?
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored private var audioSessionActive = false

    init(transcript: String = "") {
        self.transcript = transcript
    }

    func start() async {
        guard phase == .idle, transcript.isEmpty else { return }
        issue = nil
        guard let recognizer = SFSpeechRecognizer(), recognizer.supportsOnDeviceRecognition else {
            issue = "On-device dictation is unavailable for this language or device."
            return
        }
        let id = UUID()
        attempt = id
        phase = .authorizing
        let speechAllowed: Bool = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
        guard attempt == id else { return }
        guard speechAllowed else {
            finish(issue: "Allow speech recognition in Settings to dictate a draft.")
            return
        }
        let microphoneAllowed = await AVAudioApplication.requestRecordPermission()
        guard attempt == id else { return }
        guard microphoneAllowed else {
            finish(issue: "Allow microphone access in Settings to dictate a draft.")
            return
        }
        guard recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            finish(issue: "On-device dictation is currently unavailable.")
            return
        }

        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.record, mode: .measurement)
            try audio.setActive(true)
            audioSessionActive = true

            let engine = AVAudioEngine()
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                finish(issue: "An audio input is unavailable.")
                return
            }

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = true
            self.request = request
            self.recognizer = recognizer
            self.engine = engine
            transcript = ""
            input.installTap(onBus: 0, bufferSize: 1_024, format: format, block: AudioSink(request).tap)
            recognition = recognizer.recognitionTask(with: request, resultHandler: resultHandler(for: id))
            engine.prepare()
            try engine.start()
            phase = .recording
            let timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                self?.stop()
            }
            deadline = timeout
        } catch {
            finish(issue: "Couldn’t start on-device dictation.")
        }
    }

    func stop() {
        guard phase == .recording else { return }
        phase = .finishing
        stopAudio()
        request?.endAudio()
        deadline?.cancel()
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard let self else { return }
            self.finish(issue: self.transcript.isEmpty ? "No speech was detected." : nil)
        }
    }

    func handleInterruption(_ notification: Notification) {
        guard phase == .recording || phase == .finishing,
              let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              type == AVAudioSession.InterruptionType.began.rawValue else { return }
        finish(issue: transcript.isEmpty ? "Dictation was interrupted."
                                          : "Dictation was interrupted. Review the captured transcript.")
    }

    func suspend() {
        if phase != .idle { finish() }
    }

    func cancel() {
        finish()
        transcript = ""
        issue = nil
    }

    func discardTranscript() {
        guard phase == .idle else { return }
        transcript = ""
        issue = nil
    }

    private func stopAudio() {
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            self.engine = nil
        }
        if audioSessionActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            audioSessionActive = false
        }
    }

    private func finish(issue: String? = nil) {
        attempt = nil
        deadline?.cancel()
        deadline = nil
        stopAudio()
        recognition?.cancel()
        recognition = nil
        request = nil
        recognizer = nil
        self.issue = issue
        phase = .idle
    }

    private nonisolated func resultHandler(for id: UUID)
        -> @Sendable (SFSpeechRecognitionResult?, (any Error)?) -> Void {
        { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal == true
            let failed = error != nil
            Task { @MainActor [weak self] in
                guard let self, self.attempt == id else { return }
                if let text, !text.isEmpty { self.transcript = text }
                if final || failed {
                    self.finish(issue: self.transcript.isEmpty ? "Speech could not be recognized." : nil)
                }
            }
        }
    }
}

/// Appends input buffers on the audio callback thread. Removal of the tap precedes ending the request.
private final class AudioSink: @unchecked Sendable {
    private let request: SFSpeechAudioBufferRecognitionRequest

    init(_ request: SFSpeechAudioBufferRecognitionRequest) { self.request = request }

    var tap: AVAudioNodeTapBlock {
        { buffer, _ in self.request.append(buffer) }
    }
}
