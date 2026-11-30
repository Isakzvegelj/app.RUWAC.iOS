import SwiftUI

struct SavedSessionInventoryView: View {
    let host: SavedHost
    let session: RuwacSession

    var body: some View {
        SavedHostRead(
            host: host, title: session.name, loadTitle: "Load Windows and Panes",
            loadingTitle: "Loading Windows and Panes…", failureTitle: "Couldn’t Load Inventory",
            loadValue: { try await $0.inventory(in: session) }
        ) { windows, refresh in
            inventory(windows)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Refresh Inventory", systemImage: "arrow.clockwise", action: refresh)
                    }
                }
        }
        .navigationDestination(for: TerminalSelection.self) { terminal in
            SavedPaneOutputView(host: host, session: session, terminal: terminal)
        }
    }

    private func inventory(_ windows: [SessionWindow]) -> some View {
        List {
            NavigationLink {
                ThreadPickerView(host: host, session: session)
            } label: {
                Label("Resume an Agent Thread", systemImage: "bubble.left.and.bubble.right")
            }
            if windows.isEmpty {
                ContentUnavailableView("No Windows or Panes", systemImage: "rectangle.stack")
            }
            ForEach(windows) { window in
                Section {
                    ForEach(Array(window.panes.enumerated()), id: \.element.id) { index, pane in
                        let paneName = "Pane \(index + 1)"
                        let terminal = TerminalSelection(pane: pane, title: "\(windowTitle(window)) · \(paneName)")
                        NavigationLink(value: terminal) {
                            LabeledContent(paneName, value: pane.ended ? "Ended" : "Running")
                        }
                        .accessibilityIdentifier(pane.id)
                    }
                } header: {
                    Text(verbatim: windowTitle(window))
                }
            }
        }
    }

    private func windowTitle(_ window: SessionWindow) -> String {
        window.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? window.id : window.name
    }
}
