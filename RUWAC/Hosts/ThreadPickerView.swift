import SwiftUI

struct ThreadPickerView: View {
    private struct Attempt: Identifiable {
        let id = UUID()
        let provider: ThreadProvider
        let credential: SSHCredential
    }

    let host: SavedHost
    let session: RuwacSession
    @Environment(\.scenePhase) private var scenePhase
    @State private var provider = ThreadProvider.codex
    @State private var reviewing = false
    @State private var authenticating = false
    @State private var attempt: Attempt?
    @State private var opened: TerminalSelection?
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
                Button("Review New Window") { reviewing = true }
            } footer: {
                Text("Choose a saved thread in the provider’s terminal picker.")
            }
            .disabled(attempt != nil || opened != nil || uncertain)
            if let opened {
                NavigationLink("Open \(opened.title)") {
                    SavedPaneOutputView(host: host, session: session, terminal: opened)
                }
            }
            if attempt != nil { ProgressView("Opening Picker…") }
            if let issue { Text(verbatim: issue) }
        }
        .navigationTitle("Provider Picker")
        .confirmationDialog("Open a new \(provider.title) window?", isPresented: $reviewing, titleVisibility: .visible) {
            Button("Open Thread Picker") {
                if host.auth == .password { authenticating = true }
                else {
                    do { start(.phoneKey(try PhoneSSHKey.load())) }
                    catch { issue = error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(verbatim: "\(host.login) · \(session.name)\n\(provider.arguments.joined(separator: " "))")
        }
        .sheet(isPresented: $authenticating) {
            SSHPasswordSheet(login: host.login) { password in start(.password(password)) }
        }
        .task(id: attempt?.id) {
            guard let attempt else { return }
            defer { self.attempt = nil }
            let transport = SavedSSHTransport(host: host, credential: attempt.credential, allowsThreadPicker: true)
            do {
                let pane = try await RuwacClient(transport: transport)
                    .openThreadPicker(attempt.provider, in: session, operation: attempt.id)
                opened = TerminalSelection(pane: pane, title: attempt.provider.windowTitle)
            } catch {
                uncertain = (error as? ThreadPickerError) == .uncertain
                issue = error.localizedDescription
            }
        }
    }

    private func start(_ credential: SSHCredential) {
        guard scenePhase == .active, attempt == nil, opened == nil, !uncertain else { return }
        issue = nil
        attempt = Attempt(provider: provider, credential: credential)
    }
}
