import SwiftUI

enum AgentDashboardDestination: Hashable {
    case dashboard
}

struct AgentDashboard: View {
    let host: SavedHost
    let workspace: SavedHostWorkspace
    let tabActions: ConnectionTabActions?

    private struct SelectedPane: Hashable {
        let route: SavedHost
        let job: DashboardJob
    }
    @State private var search = ""

    var body: some View {
        SavedHostRead(host: host, access: workspace.access, title: "Agents and Panes", loadTitle: "Load Dashboard",
                      loadingTitle: "Loading Agents and Panes…", failureTitle: "Couldn’t Load Dashboard",
                      loadValue: { connection in
                          let route: SavedHost
                          if let pinned = workspace.startedDaemonRoute {
                              route = pinned
                          } else {
                              route = try await connection.resolvedPaneHost()
                          }
                          let transport = SavedSSHTransport.PaneChannel(session: connection, socket: route.socket)
                          let jobs = try await RuwacClient(transport: transport).dashboardJobs()
                          return (route, jobs)
                      }) { snapshot, refresh in
            let (route, jobs) = snapshot
            let visible = jobs.filter { $0.matches(search, on: host) }
            List {
                if visible.isEmpty {
                    if search.allSatisfy(\.isWhitespace) {
                        ContentUnavailableView("No Panes", systemImage: "terminal")
                    } else {
                        ContentUnavailableView.search(text: search)
                    }
                }
                section("Running agents", rows: visible.filter { $0.provider != nil }, route: route)
                section("Other panes", rows: visible.filter { $0.provider == nil }, route: route)
            }
            .searchable(text: $search, prompt: "Provider, machine, session or pane")
            .toolbar { Button("Refresh Dashboard", systemImage: "arrow.clockwise", action: refresh) }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { ConnectionTabsMenu(actions: tabActions) }
        }
        .navigationDestination(for: SelectedPane.self) { selected in
            let job = selected.job
            let pane = RuwacPane(id: job.pane, window: job.window, ended: job.ended)
            SavedPaneOutputView(host: host, workspace: workspace,
                                session: RuwacSession(id: job.session, name: job.sessionName),
                                terminal: TerminalSelection(pane: pane, title: paneTitle(for: job)),
                                initialRoute: selected.route, tabActions: tabActions, dashboardSelection: job)
        }
    }

    private func paneTitle(for job: DashboardJob) -> String {
        job.provider ?? (job.processName.isEmpty ? job.pane : job.processName)
    }

    @ViewBuilder private func section(_ title: LocalizedStringKey, rows: [DashboardJob], route: SavedHost) -> some View {
        if !rows.isEmpty {
            Section(title) {
                ForEach(rows) { job in
                    NavigationLink(value: SelectedPane(route: route, job: job)) {
                        VStack(alignment: .leading) {
                            Text(verbatim: paneTitle(for: job))
                            Text(verbatim: "\(job.sessionName) · \(job.windowName) · \(job.pane)")
                                .font(.caption).foregroundStyle(.secondary)
                            if job.ended { Text("Ended").font(.caption) }
                        }
                    }
                    .accessibilityIdentifier(job.pane)
                }
            }
        }
    }
}
