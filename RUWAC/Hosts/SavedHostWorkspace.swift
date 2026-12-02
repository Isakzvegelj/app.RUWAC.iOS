import SwiftUI

@MainActor
@Observable
final class SavedHostWorkspace {
    var path = NavigationPath()
    let access = SavedHostAccess()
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
    let actions: ConnectionTabActions?
    var beforeOpen: () -> Void = {}
    @State private var choosing = false

    var body: some View {
        if let actions {
            Button("Connection Tabs", systemImage: "square.on.square") {
                beforeOpen()
                choosing = true
            }
            .sheet(isPresented: $choosing) {
                NavigationStack {
                    List {
                        ForEach(actions.choices) { host in
                            Button(host.title) {
                                choosing = false
                                actions.select(host.id)
                            }
                            .accessibilityIdentifier("open-host-" + host.id)
                        }
                        Button("Close Current Tab", systemImage: "xmark", role: .destructive) {
                            choosing = false
                            actions.close()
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
}
