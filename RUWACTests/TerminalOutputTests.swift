import Testing
@testable import RUWAC

struct TerminalOutputTests {
    @Test func rendersNamedIndexedAndRGBColorsAndResets() {
        let output = TerminalOutput(
            "\u{1b}[0;1;92mPass\u{1b}[0;38;5;39;48;2;1;2;3m ž 界 é\u{1b}[m\n👩‍💻",
            format: .ansi
        )
        #expect(output.plainText == "Pass ž 界 é\n👩‍💻")
        #expect(output.runs == [
            .init(text: "Pass", style: .init(foreground: 0x33da7a, bold: true)),
            .init(text: " ž 界 é", style: .init(foreground: 0x00afff, background: 0x010203)),
            .init(text: "\n👩‍💻", style: .init()),
        ])
    }

    @Test func escapeStringsAndNonStyleCommandsStayOutOfDisplayText() {
        let input = "A\u{1b}]52;c;clipboard-payload\u{7}\u{1b}[2J\u{1b}Pignored\u{1b}\\"
            + "\u{009D}title\u{009C}B\u{1b}[38;2;999;1;2mC\u{1b}["
        for format: CaptureFormat? in [.ansi, .plain, nil] {
            let output = TerminalOutput(input, format: format)
            #expect(output.runs == [.init(text: "ABC", style: .init())])
        }
    }

    @Test func appliesAdditionalStylesOnlyToAnsiCaptures() {
        let input = "\u{1b}[0;2;3;4;7;8;9;48;5;255mStyled\u{1b}[0m Plain"
        #expect(TerminalOutput(input, format: .ansi).runs == [
            .init(
                text: "Styled",
                style: .init(background: 0xeeeeee, dim: true, italic: true, underline: true,
                             inverse: true, hidden: true, strike: true)
            ),
            .init(text: " Plain", style: .init()),
        ])
        #expect(TerminalOutput(input, format: nil).runs == [.init(text: "Styled Plain", style: .init())])
    }
}
