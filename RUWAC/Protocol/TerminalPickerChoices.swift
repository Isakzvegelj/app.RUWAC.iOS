import Foundation

struct TerminalPickerChoice: Equatable, Identifiable {
    let line: Int
    let number: Int
    let title: String
    let highlighted: Bool

    var id: Int { number }
}

struct TerminalPickerInput: Equatable, Sendable {
    let key: TerminalKey
    let count: Int
    let title: String
    let expectedOutput: Data
}

enum TerminalPickerChoices {
    static func choices(_ text: String, provider: ThreadProvider) -> [TerminalPickerChoice] {
        let numbered = /^[\s│┃|]*([❯›▶▸➜→>])?\s*([0-9]{1,2})[.)]\s+(\S.*)$/
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let contentEnd = lines.lastIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return [] }
        if provider == .codex, let rows = denseRows(lines) { return rows }
        var groups: [[TerminalPickerChoice]] = []
        for (index, line) in lines.enumerated() {
            guard let match = clipped(line).wholeMatch(of: numbered), let number = Int(match.2) else { continue }
            let option = TerminalPickerChoice(line: index, number: number, title: clipped(String(match.3)),
                                              highlighted: match.1 != nil)
            if let last = groups.last?.last, option.number == last.number + 1, index - last.line <= 4 {
                groups[groups.count - 1].append(option)
            } else {
                groups.append([option])
            }
        }
        guard let latest = groups.last, let last = latest.last,
              contentEnd - last.line <= 5, isLive(latest) else { return [] }
        return latest
    }

    static func input(for choice: TerminalPickerChoice, in options: [TerminalPickerChoice],
                      snapshot: PaneSnapshot) -> TerminalPickerInput? {
        guard !snapshot.ended, options.contains(choice), let active = options.first(where: \.highlighted) else { return nil }
        let movement = choice.number - active.number
        guard abs(movement) <= 20 else { return nil }
        let key: TerminalKey = movement == 0 ? .enter : (movement > 0 ? .down : .up)
        return TerminalPickerInput(key: key, count: max(1, abs(movement)), title: choice.title,
                                   expectedOutput: Data(snapshot.text.utf8))
    }

    private static func denseRows(_ lines: [String]) -> [TerminalPickerChoice]? {
        let resumeTitle = /^[\s│┃|]*Resume a previous session[\s│┃|]*$/
        let dense = /^(?:\s*([›⌄])\s+|\s{2,})(?:now|-|[0-9]+(?:s|m|h|d|w|mo|y) ago)\s{2,}(\S.*)$/
        guard let header = lines.lastIndex(where: { $0.wholeMatch(of: resumeTitle) != nil }),
              let first = lines.indices.dropFirst(header + 1).first(where: {
                  clipped(lines[$0]).wholeMatch(of: dense) != nil
              }) else { return nil }
        var choices: [TerminalPickerChoice] = []
        for index in lines.indices.dropFirst(first) {
            guard let match = clipped(lines[index]).wholeMatch(of: dense) else { break }
            choices.append(TerminalPickerChoice(line: index, number: choices.count + 1, title: clipped(String(match.2)),
                                                highlighted: match.1 != nil))
        }
        guard isLive(choices), let last = choices.last,
              let contentEnd = lines.lastIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
              contentEnd - last.line <= 5 else { return nil }
        return choices
    }

    private static func isLive(_ options: [TerminalPickerChoice]) -> Bool {
        options.count >= 2 && options.filter(\.highlighted).count == 1
    }

    private static func clipped(_ line: String) -> String {
        String(line.reversed().drop(while: { $0.isWhitespace || "│┃|".contains($0) }).reversed())
    }
}
