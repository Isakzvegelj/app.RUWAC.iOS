import SwiftUI

struct SavedSessionInventoryView: View {
    let host: SavedHost
    let workspace: SavedHostWorkspace
    let session: RuwacSession
    let tabActions: ConnectionTabActions?

    var body: some View {
        SavedHostRead(
            host: host, access: workspace.access, title: session.name, loadTitle: "Load Windows and Panes",
            loadingTitle: "Loading Windows and Panes…", failureTitle: "Couldn’t Load Inventory",
            loadValue: { transport in
                let route = workspace.startedDaemonRoute ?? host
                let client = SavedSSHTransport.PaneChannel(session: transport, socket: route.socket)
                return try await RuwacClient(transport: client).inventory(in: session)
            }
        ) { windows, refresh in
            inventory(windows)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Refresh Inventory", systemImage: "arrow.clockwise", action: refresh)
                    }
                }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { ConnectionTabsMenu(actions: tabActions) }
        }
        .navigationDestination(for: ThreadPickerDestination.self) { _ in
            ThreadPickerView(host: host, workspace: workspace, session: session)
        }
        .navigationDestination(for: TerminalSelection.self) { terminal in
            SavedPaneOutputView(host: host, workspace: workspace, session: session, terminal: terminal,
                                initialRoute: workspace.startedDaemonRoute, tabActions: tabActions)
        }
    }

    private func inventory(_ windows: [SessionWindow]) -> some View {
        List {
            NavigationLink(value: ThreadPickerDestination.picker) {
                Label("Open Provider Picker", systemImage: "bubble.left.and.bubble.right")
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
