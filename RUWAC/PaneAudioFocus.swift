@MainActor
protocol PaneAudioParticipant: AnyObject {
    func stopForAudioHandoff()
}

/// All app windows share the device's microphone and speech output.
@MainActor
final class PaneAudioFocus {
    static let shared = PaneAudioFocus()
    private weak var owner: (any PaneAudioParticipant)?

    func claim(_ next: any PaneAudioParticipant) {
        guard owner !== next else { return }
        let previous = owner
        owner = next
        previous?.stopForAudioHandoff()
    }

    func release(_ participant: any PaneAudioParticipant) {
        if owner === participant { owner = nil }
    }
}
