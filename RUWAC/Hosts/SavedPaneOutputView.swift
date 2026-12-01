import SwiftUI

@Observable
private final class SavedPaneMemory {
    var snapshot: PaneSnapshot?
    var identity: TerminalJob?
    var draft = ""
    var colors = true
    var live = true
    var deliveryNotice: String?
}

struct SavedPaneOutputView: View {
    let host: SavedHost
    let showsThreads: Bool
    @State private var active: SavedTerminalDestination
    @State private var credential: SSHCredential?
    @State private var memories: [SavedTerminalDestination.ID: SavedPaneMemory]
    @State private var inventory = SavedTerminalInventory()

    init(host: SavedHost, session: RuwacSession, terminal: TerminalSelection,
         initialCredential: SSHCredential? = nil, showsThreads: Bool = true) {
        self.host = host
        self.showsThreads = showsThreads
        let initial = SavedTerminalDestination(session: session, terminal: terminal)
        _active = State(initialValue: initial)
        _credential = State(initialValue: initialCredential)
        _memories = State(initialValue: [initial.id: SavedPaneMemory()])
    }

    var body: some View {
        if let memory = memories[active.id] {
            SavedTerminalPaneView(host: host, session: active.session, terminal: active.terminal,
                                  initialCredential: credential, showsThreads: showsThreads,
                                  memory: memory, inventory: inventory, selectTerminal: select)
                .id(active.id)
        }
    }

    private func select(_ destination: SavedTerminalDestination, using credential: SSHCredential) {
        guard destination.id != active.id else { return }
        if memories[destination.id] == nil { memories[destination.id] = SavedPaneMemory() }
        self.credential = credential
        active = destination
    }
}

private struct SavedTerminalPaneView: View {
    let host: SavedHost
    let session: RuwacSession
    let terminal: TerminalSelection
    let initialCredential: SSHCredential?
    let showsThreads: Bool
    @Bindable var memory: SavedPaneMemory
    let inventory: SavedTerminalInventory
    let selectTerminal: (SavedTerminalDestination, SSHCredential) -> Void

    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var drafting: Bool
    @State private var credential: SSHCredential?
    @State private var job: TerminalJob?
    @State private var passwordPrompt = false
    @State private var showingThreads = false
    @State private var showingSessions = false
    @State private var didStart = false
    @State private var failure: String?
    @State private var checkedOutputAvailable = false
    @State private var proposed: ProposedInput?
    @State private var confirming = false
    @State private var pending: PendingInput?
    @State private var revision = 0

    private struct Refresh: Equatable {
        let revision: Int
        let foreground: Bool
    }

    private struct ProposedInput {
        let input: TerminalInput
        let target: TerminalJob
    }

    private struct PendingInput: Identifiable {
        let id = UUID()
        let proposal: ProposedInput
        let credential: SSHCredential
    }

    private var canPickSession: Bool {
        credential != nil && pending == nil && !confirming && scenePhase == .active
    }

    private var inputEnabled: Bool {
        credential != nil && job?.acceptsInput == true && failure == nil &&
        memory.snapshot?.ended == false && memory.deliveryNotice == nil && pending == nil && scenePhase == .active
    }

    var body: some View {
        paneContent
        .navigationTitle(terminal.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if memory.snapshot != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Reconnect", systemImage: "link", action: reconnect)
                        .disabled(pending != nil)
                }
            }
            if showsThreads {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Threads", systemImage: "list.bullet.rectangle") {
                        drafting = false
                        showingThreads = true
                    }
                        .disabled(pending != nil || passwordPrompt)
                }
            }
        }
        .task {
            guard !didStart else { return }
            didStart = true
            if let initialCredential { connect(initialCredential) }
            else { reconnect() }
        }
        .task(id: Refresh(revision: revision, foreground: scenePhase == .active)) {
            guard scenePhase == .active, let credential else { return }
            await observe(using: credential)
        }
        .task(id: pending?.id) {
            guard let pending else { return }
            await deliver(pending)
        }
        .sheet(isPresented: $passwordPrompt) {
            SSHPasswordSheet(login: host.login) { connect(.password($0)) }
        }
        .sheet(isPresented: $showingSessions) { sessionsPicker }
        .sheet(isPresented: $showingThreads) {
            SavedThreadsView(host: host, initialCredential: credential)
        }
        .confirmationDialog("Send to this terminal?", isPresented: $confirming, titleVisibility: .visible) {
            Button(confirmationTitle, action: confirmSend)
            Button("Cancel", role: .cancel) { proposed = nil }
        } message: {
            if let foreground = proposed?.target.foreground {
                let process = "\(terminal.title)\n\(foreground.command) (PID \(foreground.pid))"
                let destination = foreground.cwd.map { process + "\n" + $0 } ?? process
                if let text = proposed?.input.draft {
                    Text(verbatim: destination + "\n\n" + text)
                } else {
                    Text(verbatim: destination)
                }
            }
        }
    }

    private var paneContent: some View {
        Group {
            if let snapshot = memory.snapshot {
                SnapshotPresentation(title: terminal.title, snapshot: snapshot, isDemo: false, colors: $memory.colors,
                                     refresh: refresh, statusOverride: outputStatus, canFollow: true,
                                     canRefreshFullscreen: credential != nil,
                                     openSessions: openSessionsAction)
                    .safeAreaInset(edge: .bottom, spacing: 0) { controls }
            } else if credential != nil {
                ProgressView("Loading Pane Output…")
            } else {
                ContentUnavailableView {
                    Label("Pane Output", systemImage: "terminal")
                } description: {
                    if let failure { Text(failure) }
                } actions: {
                    Button(failure == nil ? "Load Pane Output" : "Reconnect", action: reconnect)
                }
            }
        }
    }

    @ViewBuilder private var sessionsPicker: some View {
        if let credential {
            SavedTerminalSessionsView(host: host, credential: credential,
                                      current: .init(session: session, terminal: terminal),
                                      inventory: inventory) { destination in
                showingSessions = false
                selectTerminal(destination, credential)
            }
        }
    }
    private var openSessionsAction: (() -> Void)? {
        guard canPickSession else { return nil }
        return { showSessions() }
    }

    private var confirmationTitle: String {
        if case .key(let key) = proposed?.input { return "Send \(key.rawValue)" }
        if case .text(_, false) = proposed?.input { return "Paste Without Enter" }
        return "Paste and Send Enter"
    }

    private var outputStatus: LocalizedStringKey {
        if credential == nil { return "Disconnected · Last output" }
        if job?.acceptsInput == true { return memory.live ? "Live output · Connected" : "Auto-refresh paused · Connected" }
        return "Live snapshot · Read-only"
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let failure {
                Text(failure).font(.footnote).foregroundStyle(.secondary)
            }
            if let deliveryNotice = memory.deliveryNotice {
                Text(deliveryNotice).font(.footnote)
                Button("I checked the terminal") { memory.deliveryNotice = nil }
                    .disabled(!checkedOutputAvailable || credential == nil || job?.acceptsInput != true)
            }
            HStack {
                Button("Sessions", systemImage: "rectangle.stack", action: showSessions)
                    .disabled(!canPickSession)
                    .accessibilityIdentifier("terminal-sessions")
                if memory.snapshot?.ended == false {
                    Toggle("Auto-refresh output", isOn: $memory.live)
                        .font(.footnote)
                        .onChange(of: memory.live) { _, _ in refresh() }
                }
            }
            if memory.snapshot?.ended == false {
                if job?.acceptsInput == true || !memory.draft.isEmpty {
                    TextField("Terminal input", text: $memory.draft, axis: .vertical)
                        .focused($drafting)
                        .lineLimit(1...4)
                        .textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .disabled(pending != nil)
                        .accessibilityIdentifier("terminal-draft")
                    HStack {
                        Button("Send to terminal") { propose(.text(memory.draft)) }
                            .buttonStyle(.borderedProminent)
                            .disabled(!inputEnabled || TerminalInput.bracketed(memory.draft) == nil)
                        Button("Enter") { propose(.key(.enter)) }
                            .buttonStyle(.bordered)
                            .disabled(!inputEnabled)
                        Menu("Keys") {
                            Button("Paste without Enter") { propose(.text(memory.draft, sendEnter: false)) }
                                .disabled(TerminalInput.bracketed(memory.draft) == nil)
                            ForEach(TerminalKey.allCases.filter { $0 != .enter }) { key in
                                Button(key.rawValue) { propose(.key(key)) }
                            }
                        }
                        .disabled(!inputEnabled)
                        if pending != nil { ProgressView() }
                    }
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial)
    }

    private func showSessions() {
        guard canPickSession else { return }
        drafting = false
        showingSessions = true
    }

    private func reconnect() {
        guard pending == nil else { return }
        if host.auth == .password {
            passwordPrompt = true
        } else {
            do { connect(.phoneKey(try PhoneSSHKey.load())) }
            catch { disconnect(error) }
        }
    }

    private func connect(_ credential: SSHCredential) {
        failure = nil
        job = nil
        checkedOutputAvailable = false
        self.credential = credential
        revision += 1
    }

    private func disconnect(_ error: any Error) {
        failure = error.localizedDescription
        credential = nil
        job = nil
    }

    private func refresh() {
        if credential == nil { reconnect() } else { revision += 1 }
    }

    private func observe(using credential: SSHCredential) async {
        let client = RuwacClient(transport: SavedSSHTransport(host: host, credential: credential))
        do {
            let first = try await client.snapshot(of: terminal.pane, format: .ansi)
            try Task.checkCancellation()
            guard !first.ended, !terminal.pane.ended else {
                memory.snapshot = first
                job = nil
                return
            }

            if job == nil {
                do {
                    let current = try await client.terminalJob(session: session, pane: terminal.pane)
                    try Task.checkCancellation()
                    if let identity = memory.identity, !current.sameProcess(as: identity) { throw TerminalInputError.processReplaced }
                    if current.acceptsInput {
                        memory.identity = current
                        job = current
                    }
                } catch let error as RPCError where error.code == "METHOD_NOT_FOUND" {
                    // Legacy engines still support safe read-only snapshots.
                }
            }

            try Task.checkCancellation()
            memory.snapshot = first
            checkedOutputAvailable = memory.deliveryNotice != nil
            while memory.live {
                try await Task.sleep(for: .seconds(2))
                let next = try await client.snapshot(of: terminal.pane, format: .ansi)
                try Task.checkCancellation()
                if next.text != memory.snapshot?.text || next.ended != memory.snapshot?.ended || next.format != memory.snapshot?.format {
                    memory.snapshot = next
                }
                if next.ended {
                    job = nil
                    return
                }
            }
        } catch {
            if !Task.isCancelled { disconnect(error) }
        }
    }

    private func propose(_ input: TerminalInput) {
        guard inputEnabled, let job else { return }
        proposed = ProposedInput(input: input, target: job)
        confirming = true
    }

    private func confirmSend() {
        guard inputEnabled, let proposed, job == proposed.target, let credential else { return }
        pending = PendingInput(proposal: proposed, credential: credential)
        self.proposed = nil
    }

    private func requireDraftInspection(_ message: String) {
        memory.deliveryNotice = message
        job = nil
        checkedOutputAvailable = false
        if credential != nil { refresh() }
    }

    private func deliver(_ action: PendingInput) async {
        let client = RuwacClient(transport: SavedSSHTransport(host: host, credential: action.credential, allowsTerminalInput: true))
        defer { pending = nil }
        do {
            try await client.submit(action.proposal.input, to: action.proposal.target, session: session, pane: terminal.pane)
            if let sent = action.proposal.input.draft, sent.utf8.elementsEqual(memory.draft.utf8) { memory.draft = "" }
            if credential != nil { refresh() }
        } catch let error as TerminalInputError where error.requiresDraftInspection {
            requireDraftInspection(error.localizedDescription)
        } catch {
            disconnect(error)
        }
    }
}
