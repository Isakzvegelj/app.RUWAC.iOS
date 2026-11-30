import Testing
@testable import RUWAC

struct PaneDictationTests {
    @MainActor @Test func restoringTranscriptRequiresTheSameBookmarkRouteAndPaneProcess() {
        let drafts = PaneTranscripts()
        let host = SavedHost(name: "Host", hostname: "node", username: "test", socket: "/tmp/é")
        func job(_ started: UInt64, pane: String = "pane", foregroundPID: Int = 43, command: String = "agent-é") -> TerminalJob {
            TerminalJob(session: "session", window: "window", pane: pane, pid: 42, started: started,
                        phase: "running", ended: false, foreground: .init(pid: foregroundPID, command: command))
        }
        let original = job(1)
        drafts.save("review me", host: host, job: original)
        #expect(drafts.transcript(host: host, job: original) == "review me")
        #expect(drafts.transcript(host: host, job: job(2)).isEmpty)
        #expect(drafts.transcript(host: host, job: job(1, pane: "other")).isEmpty)
        #expect(drafts.transcript(host: host, job: job(1, foregroundPID: 44)).isEmpty)
        #expect(drafts.transcript(host: host, job: job(1, command: "agent-e\u{301}")).isEmpty)
        #expect(PaneTranscripts().transcript(host: host, job: original).isEmpty)
        var changed = host
        changed.socket = "/tmp/e\u{301}"
        #expect(drafts.transcript(host: changed, job: original).isEmpty)
        changed = host
        changed.fingerprint = "different"
        #expect(drafts.transcript(host: changed, job: original).isEmpty)
        drafts.save("", host: host, job: original)
        #expect(drafts.transcript(host: host, job: original).isEmpty)
    }

    @Test func transcriptStagesEditableWordsAndPreservesTypedBytes() throws {
        let typed = "e\u{301}\t"
        let staged = try PaneSpeechText.append(" hello\n\u{1B}world ", to: typed)
        #expect(Array(staged.utf8) == Array((typed + "hello world").utf8))
        #expect(try PaneSpeechText.append(" ", to: typed) == typed)
        #expect(try PaneSpeechText.append("go", to: "please") == "please go")
        #expect(throws: TerminalInputError.invalidDraft) {
            try PaneSpeechText.append("界", to: String(repeating: "a", count: 32_766))
        }
    }
}
