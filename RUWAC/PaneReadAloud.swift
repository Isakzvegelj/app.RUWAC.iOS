import AVFoundation
import Observation

@MainActor
@Observable
final class PaneReadAloud: NSObject, AVSpeechSynthesizerDelegate, PaneAudioParticipant {
    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    private var current: ObjectIdentifier?
    var isReading: Bool { current != nil }

    override init() {
        super.init()
        synthesizer.delegate = self
        synthesizer.usesApplicationAudioSession = false
    }

    func read(_ excerpt: String) {
        guard !excerpt.isEmpty else { return }
        stop()
        PaneAudioFocus.shared.claim(self)
        let utterance = AVSpeechUtterance(string: excerpt)
        current = ObjectIdentifier(utterance)
        synthesizer.speak(utterance)
    }

    func stop() {
        current = nil
        synthesizer.stopSpeaking(at: .immediate)
        PaneAudioFocus.shared.release(self)
    }

    func stopForAudioHandoff() { stop() }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        completed(ObjectIdentifier(utterance))
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        completed(ObjectIdentifier(utterance))
    }

    private nonisolated func completed(_ utterance: ObjectIdentifier) {
        Task { @MainActor [weak self] in
            guard let self, self.current == utterance else { return }
            self.current = nil
            PaneAudioFocus.shared.release(self)
        }
    }
}
