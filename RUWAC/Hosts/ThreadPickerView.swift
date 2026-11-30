import SwiftUI

struct ThreadPickerView: View {
    private enum Action {
        case list, open(AgentThread?)
    }

    private struct Attempt: Identifiable {
        let id = UUID()
        let provider: ThreadProvider
        let action: Action
        let credential: SSHCredential
    }

    let host: SavedHost
    let session: RuwacSession
    @Environment(\.scenePhase) private var scenePhase
    @State private var provider = ThreadProvider.codex
    @State private var reviewing = false
    @State private var authenticating = false
    @State private var attempt: Attempt?
    @State private var action = Action.list
    @State private var threadList: [AgentThread]?
    @State private var selectedThread: AgentThread?
    @State private var search = ""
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
                Button("Load Recent Threads") { authenticate(.list) }
                Button("Review New Window") {
                    selectedThread = nil
                    reviewing = true
                }
            } footer: {
                Text("Choose a saved thread in the provider’s terminal picker.")
            }
            .disabled(attempt != nil || opened != nil || uncertain)
            if let threadList {
                Section("Recent Threads") {
                    if threadList.isEmpty { Text("No recent threads") }
                    ForEach(threadList.filter { search.isEmpty || $0.cwd.localizedCaseInsensitiveContains(search)
                                                          || $0.id.localizedCaseInsensitiveContains(search) }) { thread in
                        Button {
                            selectedThread = thread
                            reviewing = true
                        } label: {
                            VStack(alignment: .leading) {
                                Text(verbatim: thread.cwd)
                                Text(verbatim: thread.id).font(.caption).foregroundStyle(.secondary)
                                Text(Date(timeIntervalSince1970: TimeInterval(thread.updated)), style: .relative)
                                    .font(.caption)
                            }
                        }
                    }
                }
                .disabled(attempt != nil || opened != nil || uncertain)
            }
            if let opened {
                NavigationLink("Open \(opened.title)") {
                    SavedPaneOutputView(host: host, session: session, terminal: opened)
                }
            }
            if let attempt {
                switch attempt.action {
                case .list: ProgressView("Loading Threads…")
                case .open: ProgressView("Opening Window…")
                }
            }
            if let issue { Text(verbatim: issue) }
        }
        .navigationTitle("Resume an Agent Thread")
        .searchable(text: $search, prompt: "Thread ID or folder")
        .onChange(of: provider) { _, _ in
            threadList = nil
            selectedThread = nil
            search = ""
            issue = nil
        }
        .confirmationDialog("Open a new \(provider.title) window?", isPresented: $reviewing, titleVisibility: .visible) {
            Button(selectedThread == nil ? "Open Thread Picker" : "Resume Selected Thread") {
                authenticate(.open(selectedThread))
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let thread = selectedThread {
                Text(verbatim: "\(host.login) · \(session.name)\n\(provider.title) · \(thread.id)\n\(thread.cwd)")
            } else {
                Text(verbatim: "\(host.login) · \(session.name)\n\(provider.arguments.joined(separator: " "))")
            }
        }
        .sheet(isPresented: $authenticating) {
            SSHPasswordSheet(login: host.login, connect: start)
        }
        .task(id: attempt?.id) {
            guard let attempt else { return }
            defer { self.attempt = nil }
            var transport = SavedSSHTransport(host: host, credential: attempt.credential)
            do {
                switch attempt.action {
                case .list:
                    let rows = try await transport.threads(for: attempt.provider)
                    try Task.checkCancellation()
                    threadList = rows
                case .open(let thread):
                    if let thread {
                        let current = try await transport.threads(for: attempt.provider)
                        guard current.contains(where: { $0.hasSameTarget(as: thread) }) else {
                            throw ThreadPickerError.threadChanged
                        }
                    }
                    guard scenePhase == .active else { throw CancellationError() }
                    transport.allowsThreadPicker = true
                    transport.reviewedThread = thread
                    let pane = try await RuwacClient(transport: transport)
                        .openThreadPicker(attempt.provider, in: session, operation: attempt.id, thread: thread)
                    opened = TerminalSelection(pane: pane, title: attempt.provider.windowTitle)
                }
            } catch {
                uncertain = (error as? ThreadPickerError) == .uncertain
                issue = error.localizedDescription
            }
        }
    }

    private func authenticate(_ requested: Action) {
        action = requested
        if host.auth == .password { authenticating = true }
        else {
            do { start(.phoneKey(try PhoneSSHKey.load())) }
            catch { issue = error.localizedDescription }
        }
    }

    private func start(_ credential: SSHCredential) {
        guard scenePhase == .active, attempt == nil, opened == nil, !uncertain else { return }
        issue = nil
        attempt = Attempt(provider: provider, action: action, credential: credential)
    }
}
