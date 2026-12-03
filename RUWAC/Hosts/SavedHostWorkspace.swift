import SwiftUI

@MainActor
@Observable
final class SavedHostWorkspace {
    var path = NavigationPath()
    var startedDaemonRoute: SavedHost?
    let access = SavedHostAccess()
    let savedThreads = SavedThreadCache()
    @ObservationIgnored private var terminals: [TerminalKey: SavedTerminalWorkspace] = [:]

    private struct TerminalKey: Hashable {
        let destination: SavedTerminalDestination.ID
        let socket: Data?
        let dashboardSelection: DashboardJob?
    }

    func terminal(_ destination: SavedTerminalDestination, route: SavedHost?,
                  dashboardSelection: DashboardJob?) -> SavedTerminalWorkspace {
        let key = TerminalKey(destination: destination.id, socket: route.map { Data($0.socket.utf8) },
                              dashboardSelection: dashboardSelection)
        if let existing = terminals[key] { return existing }
        let created = SavedTerminalWorkspace(destination, route: route, dashboardSelection: dashboardSelection)
        terminals[key] = created
        return created
    }
}

struct ConnectionTabActions: Sendable {
    struct Choice: Identifiable, Sendable {
        let id: String
        let title: String
    }

    let choices: [Choice]
    let select: @MainActor @Sendable (String) -> Void
    let close: @MainActor @Sendable () -> Void
}

struct ConnectionTabsMenu: View {
    private enum Choice {
        case open(String), close
    }

    let actions: ConnectionTabActions?
    var beforeOpen: () -> Void = {}
    @State private var choosing = false
    @State private var selectedChoice: Choice?

    var body: some View {
        if let actions {
            Button("Connection Tabs", systemImage: "square.on.square") {
                beforeOpen()
                choosing = true
            }
            .sheet(isPresented: $choosing, onDismiss: { applyChoice(actions) }) {
                NavigationStack {
                    List {
                        ForEach(actions.choices) { host in
                            Button {
                                choose(.open(host.id))
                            } label: {
                                Text(host.title)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("open-host-" + host.id)
                        }
                        Button("Close Current Tab", systemImage: "xmark", role: .destructive) {
                            choose(.close)
                        }
                    }
                    .navigationTitle("Connection Tabs")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { choosing = false }
                        }
                    }
                }
            }
        }
    }

    private func choose(_ choice: Choice) {
        selectedChoice = choice
        choosing = false
    }

    private func applyChoice(_ actions: ConnectionTabActions) {
        let choice = selectedChoice
        selectedChoice = nil
        switch choice {
        case .open(let id): actions.select(id)
        case .close: actions.close()
        case nil: break
        }
    }
}
