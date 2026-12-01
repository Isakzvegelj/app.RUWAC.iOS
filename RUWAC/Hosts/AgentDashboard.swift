import SwiftUI

struct AgentDashboard: View {
    let host: SavedHost
    @State private var search = ""

    var body: some View {
        SavedHostRead(host: host, title: "Agents and Panes", loadTitle: "Load Dashboard",
                      loadingTitle: "Loading Agents and Panes…", failureTitle: "Couldn’t Load Dashboard",
                      loadValue: { try await $0.dashboardJobs() }) { jobs, refresh in
            let visible = jobs.filter { $0.matches(search) }
            List {
                if visible.isEmpty {
                    if search.isEmpty {
                        ContentUnavailableView("No Panes", systemImage: "terminal")
                    } else {
                        ContentUnavailableView.search(text: search)
                    }
                }
                section("Running agents", rows: visible.filter { $0.provider != nil })
                section("Other panes", rows: visible.filter { $0.provider == nil })
            }
            .searchable(text: $search, prompt: "Agent, session, window or pane")
            .toolbar { Button("Refresh Dashboard", systemImage: "arrow.clockwise", action: refresh) }
        }
    }

    @ViewBuilder private func section(_ title: LocalizedStringKey, rows: [DashboardJob]) -> some View {
        if !rows.isEmpty {
            Section(title) {
                ForEach(rows) { job in
                    let name = job.provider ?? (job.processName.isEmpty ? job.pane : job.processName)
                    NavigationLink {
                        SavedPaneOutputView(host: host, session: RuwacSession(id: job.session, name: job.sessionName),
                                            terminal: TerminalSelection(pane: RuwacPane(id: job.pane, window: job.window,
                                                                                      ended: job.ended), title: name),
                                            dashboardSelection: job)
                    } label: {
                        VStack(alignment: .leading) {
                            Text(verbatim: name)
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
