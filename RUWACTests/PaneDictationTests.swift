import Testing
@testable import RUWAC

struct PaneDictationTests {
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
