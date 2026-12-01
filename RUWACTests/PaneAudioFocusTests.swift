import Testing
@testable import RUWAC

struct PaneAudioFocusTests {
    @MainActor private final class Participant: PaneAudioParticipant {
        let focus: PaneAudioFocus
        var stops = 0

        init(_ focus: PaneAudioFocus) { self.focus = focus }

        func stopForAudioHandoff() {
            stops += 1
            focus.release(self)
        }
    }

    @MainActor @Test func switchingWindowsStopsOnlyThePreviousParticipant() {
        let focus = PaneAudioFocus()
        let reader = Participant(focus)
        let microphone = Participant(focus)
        let otherWindow = Participant(focus)
        focus.claim(reader)
        focus.claim(reader)
        #expect(reader.stops == 0)
        focus.claim(microphone)
        #expect(reader.stops == 1)
        focus.release(reader)
        focus.claim(otherWindow)
        #expect(microphone.stops == 1)
        focus.release(otherWindow)
        focus.claim(reader)
        #expect(otherWindow.stops == 0)
    }
}
