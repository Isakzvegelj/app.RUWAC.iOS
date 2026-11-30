import SwiftUI

extension TerminalOutput {
    func attributedText(foreground: Color, background: Color) -> AttributedString {
        var text = AttributedString()
        for run in runs {
            let style = run.style
            var ink = style.foreground.map(Self.color) ?? foreground
            var paper = style.background.map(Self.color) ?? background
            if style.inverse { swap(&ink, &paper) }

            var segment = AttributedString(run.text)
            segment.foregroundColor = style.hidden ? paper : ink.opacity(style.dim ? 0.65 : 1)
            if style.inverse || style.background != nil { segment.backgroundColor = paper }
            var font = Font.system(.body, design: .monospaced)
            if style.bold { font = font.bold() }
            if style.italic { font = font.italic() }
            segment.font = font
            if style.underline { segment.underlineStyle = .single }
            if style.strike { segment.strikethroughStyle = .single }
            text += segment
        }
        return text
    }

    private static func color(_ rgb: UInt32) -> Color {
        Color(
            red: Double(rgb >> 16) / 255,
            green: Double((rgb >> 8) & 0xff) / 255,
            blue: Double(rgb & 0xff) / 255
        )
    }
}
