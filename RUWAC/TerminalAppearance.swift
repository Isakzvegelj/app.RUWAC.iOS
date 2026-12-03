import SwiftUI

enum TerminalAppearance: String, CaseIterable, Identifiable {
    case system, graphite, nocturne, fjord, ember, paper, contrast

    static let preferenceKey = "terminalPalette"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "System"
        case .graphite: "Graphite"
        case .nocturne: "Nocturne"
        case .fjord: "Fjord"
        case .ember: "Ember"
        case .paper: "Paper"
        case .contrast: "High contrast"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .paper: .light
        default: .dark
        }
    }

    var background: Color { palette.map { Self.color($0.surface) } ?? Color(uiColor: .systemBackground) }
    var foreground: Color { palette.map { Self.color($0.text) } ?? Color(uiColor: .label) }
    var accent: Color? { palette.map { Self.color($0.accent) } }

    private var palette: (surface: UInt32, text: UInt32, accent: UInt32)? {
        switch self {
        case .system: nil
        case .graphite: (0x1e1f23, 0xe7e7ea, 0x7aa7f5)
        case .nocturne: (0x1c1e2c, 0xe9e9ed, 0x9184d9)
        case .fjord: (0x2e3440, 0xeceff4, 0x88c0d0)
        case .ember: (0x23201c, 0xebdbb2, 0xe0a04a)
        case .paper: (0xe9e7e1, 0x1e1e1c, 0x3563c9)
        case .contrast: (0x0c0c0c, 0xffffff, 0xffd60a)
        }
    }

    private static func color(_ rgb: UInt32) -> Color {
        Color(red: Double(rgb >> 16) / 255,
              green: Double((rgb >> 8) & 0xff) / 255,
              blue: Double(rgb & 0xff) / 255)
    }
}

struct TerminalAppearancePicker: View {
    @AppStorage(TerminalAppearance.preferenceKey) private var selection = TerminalAppearance.system

    var body: some View {
        List(TerminalAppearance.allCases) { appearance in
            Button {
                selection = appearance
            } label: {
                HStack {
                    Text("Aa")
                        .font(.system(.caption, design: .monospaced).bold())
                        .foregroundStyle(appearance.foreground)
                        .padding(6)
                        .background(appearance.background, in: RoundedRectangle(cornerRadius: 5))
                        .accessibilityHidden(true)
                    Text(verbatim: appearance.title)
                    Spacer()
                    if selection == appearance {
                        Image(systemName: "checkmark")
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selection == appearance ? .isSelected : [])
            .accessibilityIdentifier("terminal-palette-" + appearance.rawValue)
        }
        .navigationTitle("Terminal Palette")
    }
}
