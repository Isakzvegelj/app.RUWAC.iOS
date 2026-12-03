import SwiftUI

enum ThreadPickerDestination: Hashable {
    case picker
}

struct ThreadPickerView: View {
    private struct Lookup: Identifiable {
        let id = UUID()
        let provider: ThreadProvider
        let connection: SavedSSHTransport
    }

    private struct Opened {
        let host: SavedHost
        let terminal: TerminalSelection
    }

    let host: SavedHost
    let workspace: SavedHostWorkspace
    private var access: SavedHostAccess { workspace.access }
    let session: RuwacSession
    @Environment(\.scenePhase) private var scenePhase
    @State private var provider = ThreadProvider.codex
    @State private var reviewing = false
    @State private var authenticating = false
    @State private var lookup: Lookup?
    @State private var review: ReviewedThreadPicker?
    @State private var attempt: ReviewedThreadPicker?
    @State private var opened: Opened?
    @State private var issue: String?
    @State private var uncertain = false

    var body: some View {
        Form {
            Section("Destination") {
                LabeledContent("Host", value: host.login)
                LabeledContent("Session", value: session.name)
                Text(verbatim: session.id).font(.caption).textSelection(.enabled)
            }
            Section {
                Picker("Provider", selection: $provider) {
                    ForEach(ThreadProvider.allCases) { Text(verbatim: $0.title).tag($0) }
                }
                Button("Review New Window", action: requestReview)
            } footer: {
                Text("Choose a saved thread in the provider’s terminal picker.")
            }
            .disabled(lookup != nil || attempt != nil || opened != nil || uncertain)
            if let opened {
                NavigationLink("Open \(opened.terminal.title)") {
                    SavedPaneOutputView(host: host, workspace: workspace, session: session, terminal: opened.terminal,
                                        initialRoute: opened.host)
                }
            }
            if lookup != nil { ProgressView("Checking RUWAC connection…") }
            if attempt != nil { ProgressView("Opening Picker…") }
            if let issue { Text(verbatim: issue) }
        }
        .navigationTitle("Provider Picker")
        .confirmationDialog("Open a new \(provider.title) window?", isPresented: $reviewing,
                            titleVisibility: .visible, presenting: review) { checked in
            Button("Open Thread Picker") {
                guard scenePhase == .active, review?.id == checked.id else { return }
                attempt = checked
                review = nil
            }
            Button("Cancel", role: .cancel) { review = nil }
        } message: { checked in
            Text(verbatim: "\(checked.route.login) · \(checked.session.name)\n\(checked.route.socket)\n\(checked.provider.arguments.joined(separator: " "))")
        }
        .sheet(isPresented: $authenticating) {
            SSHPasswordSheet(host: host, connect: start)
        }
        .task(id: lookup?.id) {
            guard let lookup else { return }
            defer { if self.lookup?.id == lookup.id { self.lookup = nil } }
            do {
                let checked = try await ReviewedThreadPicker(provider: lookup.provider, session: session,
                                                            connection: lookup.connection,
                                                            startedDaemonRoute: workspace.startedDaemonRoute)
                try Task.checkCancellation()
                guard self.lookup?.id == lookup.id, scenePhase == .active else { return }
                access.remember(lookup.connection)
                review = checked
                reviewing = true
            } catch {
                if !Task.isCancelled, self.lookup?.id == lookup.id { issue = error.localizedDescription }
            }
        }
        .task(id: attempt?.id) {
            guard let attempt else { return }
            defer { self.attempt = nil }
            do {
                let pane = try await attempt.open()
                opened = Opened(host: attempt.route, terminal: TerminalSelection(pane: pane, title: attempt.provider.windowTitle))
            } catch {
                uncertain = (error as? ThreadPickerError) == .uncertain
                issue = error.localizedDescription
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                lookup = nil
                review = nil
                reviewing = false
                authenticating = false
            }
        }
    }

    private func requestReview() {
        issue = nil
        if let current = access.current(for: host) { start(current) }
        else if let saved = SavedHostPassword.connection(for: host) { start(saved) }
        else if host.auth == .password { authenticating = true }
        else {
            do { start(.init(host: host, credential: .phoneKey(try PhoneSSHKey.load()))) }
            catch { issue = error.localizedDescription }
        }
    }

    private func start(_ connection: SavedSSHTransport) {
        guard scenePhase == .active, lookup == nil, attempt == nil, opened == nil, !uncertain else { return }
        lookup = Lookup(provider: provider, connection: connection)
    }
}
