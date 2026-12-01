import AVFoundation
import SwiftUI

struct SavedPaneOutputView: View {
    let host: SavedHost
    let session: RuwacSession
    let terminal: TerminalSelection
    var initialCredential: SSHCredential? = nil
    var showsThreads = true

    @Environment(PaneTranscripts.self) private var paneTranscripts
    @Environment(\.connectionTabActive) private var tabActive
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var drafting: Bool
    @State private var credential: SSHCredential?
    @State private var snapshot: PaneSnapshot?
    @State private var identity: TerminalJob?
    @State private var job: TerminalJob?
    @State private var draft = ""
    @State private var colors = true
    @State private var live = true
    @State private var passwordPrompt = false
    @State private var showingThreads = false
    @State private var didStart = false
    @State private var failure: String?
    @State private var deliveryNotice: String?
    @State private var checkedOutputAvailable = false
    @State private var proposed: ProposedInput?
    @State private var confirming = false
    @State private var pending: PendingInput?
    @State private var revision = 0

    @State private var dictation = PaneDictation()
    @State private var dictationNotice: String?
    @State private var transcriptReview: UUID?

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
        snapshot?.ended == false && deliveryNotice == nil && pending == nil && tabActive && scenePhase == .active
            && transcriptReview == nil && dictation.phase == .idle && dictation.transcript.isEmpty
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
                        suspendDictation()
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
        .task(id: Refresh(revision: revision, foreground: tabActive && scenePhase == .active)) {
            guard tabActive, scenePhase == .active, let credential else { return }
            await observe(using: credential)
        }
        .task(id: pending?.id) {
            guard let pending else { return }
            await deliver(pending)
        }
        .task(id: transcriptReview) {
            guard let transcriptReview else { return }
            await reviewDictationTarget(transcriptReview)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { transcriptReview = nil }
            if phase == .background { suspendDictation() }
        }
        .onChange(of: tabActive) { _, active in
            if !active {
                suspendDictation()
                drafting = false
                showingThreads = false
                job = nil
                checkedOutputAvailable = false
                passwordPrompt = false
                confirming = false
                proposed = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) {
            dictation.handleInterruption($0)
        }
        .onDisappear {
            suspendDictation()
            if let identity {
                paneTranscripts.save(dictation.transcript, host: host, job: identity)
            }
        }
        .sheet(isPresented: $passwordPrompt) {
            SSHPasswordSheet(login: host.login) { connect(.password($0)) }
        }
        .sheet(isPresented: $showingThreads) {
            SavedThreadsView(host: host, initialCredential: credential)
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

    @ViewBuilder
    private var dictationControls: some View {
        switch dictation.phase {
        case .idle where dictation.transcript.isEmpty:
            Button("Dictate", systemImage: "mic") {
                dictationNotice = nil
                transcriptReview = UUID()
            }
            .disabled(!canReviewDictation)
        case .idle:
            Button("Add to Draft", systemImage: "text.append") {
                transcriptReview = UUID()
            }
            .disabled(!canReviewDictation)
            Button("Discard Transcript", role: .destructive) {
                transcriptReview = nil
                dictationNotice = nil
                dictation.discardTranscript()
            }
        case .authorizing:
            ProgressView("Preparing Dictation…")
            Button("Cancel Dictation") { dictation.cancel() }
        case .recording:
            Button("Stop Dictation", systemImage: "stop.circle") { dictation.stop() }
        case .finishing:
            ProgressView("Finishing Dictation…")
            Button("Cancel Dictation") { dictation.cancel() }
        }
        if transcriptReview != nil && dictation.phase == .idle { ProgressView("Checking terminal…") }
        if !dictation.transcript.isEmpty {
            Text(verbatim: dictation.transcript)
                .font(.callout)
                .accessibilityLabel("Dictation transcript")
                .accessibilityValue(dictation.transcript)
        }
        if let issue = dictation.issue {
            Text(issue).font(.footnote).foregroundStyle(.secondary)
        }
        if let dictationNotice { Text(dictationNotice).font(.footnote) }
    }

    private func suspendDictation() {
        transcriptReview = nil
        dictation.suspend()
    }

    private var canReviewDictation: Bool {
        transcriptReview == nil && credential != nil && job?.acceptsInput == true && snapshot?.ended == false &&
        pending == nil && deliveryNotice == nil && !confirming && !passwordPrompt && tabActive && scenePhase == .active
    }

    private func reviewDictationTarget(_ review: UUID) async {
        defer { if transcriptReview == review { transcriptReview = nil } }
        guard let target = job, let credential, dictation.phase == .idle, tabActive, scenePhase == .active else { return }
        let recording = dictation
        let client = RuwacClient(transport: SavedSSHTransport(host: host, credential: credential))
        do {
            try await client.verify(target, session: session, pane: terminal.pane)
            try Task.checkCancellation()
            guard transcriptReview == review, tabActive, scenePhase == .active, recording === dictation,
                  job == target, snapshot?.ended == false else { return }
            dictationNotice = nil
            if recording.transcript.isEmpty {
                await recording.start()
            } else {
                draft = try PaneSpeechText.append(recording.transcript, to: draft)
                recording.discardTranscript()
            }
        } catch {
            if transcriptReview == review && !Task.isCancelled { dictationNotice = error.localizedDescription }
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
            if let deliveryNotice {
                Text(deliveryNotice).font(.footnote)
                Button("I checked the terminal") { self.deliveryNotice = nil }
                    .disabled(!checkedOutputAvailable || credential == nil || job?.acceptsInput != true)
            }
            if snapshot?.ended == false {
                Toggle("Auto-refresh output", isOn: $live)
                    .font(.footnote)
                    .onChange(of: live) { _, _ in refresh() }
                if job?.acceptsInput == true || !draft.isEmpty || !dictation.transcript.isEmpty || dictation.phase != .idle {
                    TextField("Terminal input", text: $draft, axis: .vertical)
                        .focused($drafting)
                        .lineLimit(1...4)
                        .textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .disabled(pending != nil)
                        .accessibilityIdentifier("terminal-draft")
                    dictationControls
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
        suspendDictation()
        if host.auth == .password {
            passwordPrompt = true
        } else {
            do { connect(.phoneKey(try PhoneSSHKey.load())) }
            catch { disconnect(error) }
        }
    }

    private func connect(_ credential: SSHCredential) {
        suspendDictation()
        failure = nil
        job = nil
        checkedOutputAvailable = false
        self.credential = credential
        revision += 1
    }

    private func disconnect(_ error: any Error) {
        suspendDictation()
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
                suspendDictation()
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
                        if let restored = paneTranscripts.restoredTranscript(host: host, previous: identity,
                                                                             current: current, pending: dictation.transcript) {
                            dictation.cancel()
                            dictationNotice = nil
                            dictation = PaneDictation(transcript: restored)
                        }
                        identity = current
                        job = current
                    }
                } catch let error as RPCError where error.code == "METHOD_NOT_FOUND" {
                    // Legacy engines still support safe read-only snapshots.
                }
            }

            try Task.checkCancellation()
            snapshot = first
            checkedOutputAvailable = deliveryNotice != nil
            while live {
                try await Task.sleep(for: .seconds(2))
                let next = try await client.snapshot(of: terminal.pane, format: .ansi)
                try Task.checkCancellation()
                if next.text != snapshot?.text || next.ended != snapshot?.ended || next.format != snapshot?.format {
                    snapshot = next
                }
                if next.ended {
                    suspendDictation()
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
        deliveryNotice = message
        job = nil
        checkedOutputAvailable = false
        if credential != nil { refresh() }
    }

    private func deliver(_ action: PendingInput) async {
        let client = RuwacClient(transport: SavedSSHTransport(host: host, credential: action.credential, allowsTerminalInput: true))
        defer { pending = nil }
        do {
            try await client.submit(action.proposal.input, to: action.proposal.target, session: session, pane: terminal.pane)
            if case .text(let sent) = action.proposal.input, sent == draft { draft = "" }
            if credential != nil { refresh() }
        } catch let error as TerminalInputError where error.requiresDraftInspection {
            requireDraftInspection(error.localizedDescription)
        } catch {
            disconnect(error)
        }
    }
}
