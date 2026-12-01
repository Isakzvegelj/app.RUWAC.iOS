import SwiftUI

struct SavedTerminalDestination: Identifiable {
    struct ID: Hashable {
        let session: String
        let window: String
        let pane: String
    }

    let session: RuwacSession
    let terminal: TerminalSelection

    var id: ID { ID(session: session.id, window: terminal.pane.window, pane: terminal.pane.id) }
}

@Observable
final class SavedTerminalInventory {
    struct Entry: Identifiable {
        let session: RuwacSession
        let windows: [SessionWindow]
        var id: String { session.id }
    }

    var entries: [Entry] = []
}

struct SavedTerminalSessionsView: View {
    let host: SavedHost
    let credential: SSHCredential
    let current: SavedTerminalDestination
    let inventory: SavedTerminalInventory
    let select: (SavedTerminalDestination) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var revision = 0
    @State private var loading = true
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            List {
                if loading { ProgressView("Refreshing Sessions…") }
                if let failure { Text(failure).foregroundStyle(.secondary) }
                if inventory.entries.isEmpty, !loading, failure == nil {
                    ContentUnavailableView("No Sessions", systemImage: "rectangle.stack")
                }
                ForEach(inventory.entries) { entry in
                    Section {
                        if entry.windows.isEmpty {
                            Text("No Windows or Panes").foregroundStyle(.secondary)
                        }
                        ForEach(entry.windows) { window in
                            let name = window.name.isEmpty ? window.id : window.name
                            ForEach(Array(window.panes.enumerated()), id: \.element.id) { index, pane in
                                let title = window.panes.count == 1 ? name : "\(name) · Pane \(index + 1)"
                                let destination = SavedTerminalDestination(session: entry.session,
                                    terminal: TerminalSelection(pane: pane, title: title))
                                Button {
                                    if destination.id == current.id { dismiss() } else { select(destination) }
                                } label: {
                                    LabeledContent(title, value: destination.id == current.id ? "Current" :
                                                   (pane.ended ? "Ended" : "Running"))
                                }
                                .accessibilityIdentifier("session-terminal-\(pane.id)")
                            }
                        }
                    } header: {
                        Text(verbatim: entry.session.name)
                    }
                }
            }
            .navigationTitle("RUWAC Sessions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("Refresh Sessions", systemImage: "arrow.clockwise") { revision += 1 }
                }
            }
        }
        .task(id: revision) { await refresh() }
    }

    private func refresh() async {
        loading = true
        failure = nil
        let client = RuwacClient(transport: SavedSSHTransport(host: host, credential: credential))
        do {
            let sessions = try await client.sessions()
            var entries: [SavedTerminalInventory.Entry] = []
            for session in sessions {
                do {
                    let windows = try await client.inventory(in: session)
                    try Task.checkCancellation()
                    entries.append(.init(session: session, windows: windows))
                } catch let error as RPCError where error.code == "STALE_ID" {
                    try Task.checkCancellation()
                }
            }
            try Task.checkCancellation()
            inventory.entries = entries
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
        if !Task.isCancelled { loading = false }
    }
}
