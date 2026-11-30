import SwiftUI

struct SavedPaneOutputView: View {
    let host: SavedHost
    let session: RuwacSession
    let terminal: TerminalSelection
    var initialCredential: SSHCredential? = nil
    var showsThreads = true

    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var drafting: Bool
    @State private var credential: SSHCredential?
    @State private var snapshot: PaneSnapshot?
    @State private var observedHost: SavedHost?
    @State private var identity: TerminalJob?
    @State private var job: TerminalJob?
    @State private var draft = ""
    @State private var colors = true
    @State private var live = true
    @State private var passwordPrompt = false
    @State private var showingThreads = false
    @State private var didStart = false
    @State private var failure: String?
    @State private var uncertain = false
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

    private var inputEnabled: Bool {
        credential != nil && job?.acceptsInput == true && failure == nil &&
        snapshot?.ended == false && !uncertain && pending == nil && scenePhase == .active
    }

    var body: some View {
        Group {
            if let snapshot {
                SnapshotPresentation(title: terminal.title, snapshot: snapshot, isDemo: false, colors: $colors,
                                     refresh: refresh, statusOverride: outputStatus, canFollow: true)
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
        .navigationTitle(terminal.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if snapshot != nil {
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
        .sheet(isPresented: $showingThreads) {
            SavedThreadsView(host: observedHost ?? host, initialCredential: credential)
        }
        .confirmationDialog("Send to this terminal?", isPresented: $confirming, titleVisibility: .visible) {
            Button(confirmationTitle, action: confirmSend)
            Button("Cancel", role: .cancel) { proposed = nil }
        } message: {
            if let foreground = proposed?.target.foreground {
                Text("\(terminal.title)\n\(foreground.command) (PID \(foreground.pid))")
            }
        }
    }

    private var confirmationTitle: String {
        if case .key(let key) = proposed?.input { return "Send \(key.rawValue)" }
        return "Paste and Send Enter"
    }

    private var outputStatus: LocalizedStringKey {
        if credential == nil { return "Disconnected · Last output" }
        if job?.acceptsInput == true { return live ? "Live output · Connected" : "Auto-refresh paused · Connected" }
        return "Live snapshot · Read-only"
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let failure {
                Text(failure).font(.footnote).foregroundStyle(.secondary)
            }
            if uncertain {
                Text(TerminalInputError.deliveryUncertain.localizedDescription).font(.footnote)
                Button("I checked the terminal") { uncertain = false }
                    .disabled(!checkedOutputAvailable || credential == nil || job?.acceptsInput != true)
            }
            if snapshot?.ended == false {
                Toggle("Auto-refresh output", isOn: $live)
                    .font(.footnote)
                    .onChange(of: live) { _, _ in refresh() }
                if job?.acceptsInput == true || !draft.isEmpty {
                    TextField("Terminal input", text: $draft, axis: .vertical)
                        .focused($drafting)
                        .lineLimit(1...4)
                        .textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .disabled(pending != nil)
                        .accessibilityIdentifier("terminal-draft")
                    HStack {
                        Button("Send to terminal") { propose(.text(draft)) }
                            .buttonStyle(.borderedProminent)
                            .disabled(!inputEnabled || TerminalInput.bracketed(draft) == nil)
                        Button("Enter") { propose(.key(.enter)) }
                            .buttonStyle(.bordered)
                            .disabled(!inputEnabled)
                        Menu("Keys") {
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
        do {
            let route: SavedHost
            if let observedHost {
                route = observedHost
            } else {
                route = try await SavedSSHTransport(host: host, credential: credential).resolvedPaneHost()
                try Task.checkCancellation()
                observedHost = route
            }
            let transport = SavedSSHTransport(host: route, credential: credential)
            let client = RuwacClient(transport: transport)
            let first = try await client.snapshot(of: terminal.pane, format: .ansi)
            try Task.checkCancellation()
            guard !first.ended, !terminal.pane.ended else {
                snapshot = first
                job = nil
                return
            }

            if job == nil {
                do {
                    let current = try await client.terminalJob(session: session, pane: terminal.pane)
                    try Task.checkCancellation()
                    if let identity, !current.sameProcess(as: identity) { throw TerminalInputError.processReplaced }
                    if current.acceptsInput {
                        identity = current
                        job = current
                    }
                } catch let error as RPCError where error.code == "METHOD_NOT_FOUND" {
                    // Legacy engines still support safe read-only snapshots.
                }
            }

            try Task.checkCancellation()
            snapshot = first
            checkedOutputAvailable = uncertain
            guard live else { return }
            if let subscription = try? transport.outputEvents() {
                defer { subscription.cancel() }
                var iterator = subscription.refreshes.makeAsyncIterator()
                while live {
                    // Older daemons and lost event channels fall back to bounded polling.
                    guard (try? await iterator.next()) != nil else { break }
                    try await Task.sleep(for: .milliseconds(250))
                    if try await refreshSnapshot(using: client) { return }
                }
            }
            while live {
                try await Task.sleep(for: .seconds(2))
                if try await refreshSnapshot(using: client) { return }
            }
        } catch {
            if !Task.isCancelled { disconnect(error) }
        }
    }

    private func refreshSnapshot(using client: RuwacClient) async throws -> Bool {
        try Task.checkCancellation()
        let next = try await client.snapshot(of: terminal.pane, format: .ansi)
        try Task.checkCancellation()
        if next.text != snapshot?.text || next.ended != snapshot?.ended || next.format != snapshot?.format {
            snapshot = next
        }
        if next.ended { job = nil }
        return next.ended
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

    private func deliver(_ action: PendingInput) async {
        let client = RuwacClient(transport: SavedSSHTransport(host: observedHost ?? host, credential: action.credential, allowsTerminalInput: true))
        defer { pending = nil }
        do {
            try await client.submit(action.proposal.input, to: action.proposal.target, session: session, pane: terminal.pane)
            if case .text(let sent) = action.proposal.input, sent == draft { draft = "" }
            if credential != nil { refresh() }
        } catch TerminalInputError.deliveryUncertain {
            uncertain = true
            checkedOutputAvailable = false
            if credential != nil { refresh() }
        } catch {
            disconnect(error)
        }
    }
}
