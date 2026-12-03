import AVFoundation
import SwiftUI

@Observable
final class SavedPaneMemory {
    var observedHost: SavedHost?
    var dashboardSelection: DashboardJob?
    var snapshot: PaneSnapshot?
    var identity: TerminalJob?
    var draft = ""
    var selectedImage: PanePNG?
    var reviewedImage: PaneImageReview?
    var colors = true
    var following = true
    var live = true
    var deliveryNotice: String?
    var unconfirmedWindow = false
}

@MainActor
@Observable
final class SavedTerminalWorkspace {
    private(set) var active: SavedTerminalDestination
    private(set) var memories: [SavedTerminalDestination.ID: SavedPaneMemory]
    let inventory = SavedTerminalInventory()

    init(_ initial: SavedTerminalDestination, route: SavedHost?, dashboardSelection: DashboardJob? = nil) {
        active = initial
        let memory = SavedPaneMemory()
        memory.observedHost = route
        memory.dashboardSelection = dashboardSelection
        memories = [initial.id: memory]
    }

    func select(_ destination: SavedTerminalDestination) {
        guard destination.id != active.id else { return }
        if memories[destination.id] == nil {
            let memory = SavedPaneMemory()
            memory.observedHost = memories[active.id]?.observedHost
            memories[destination.id] = memory
        }
        active = destination
    }
}

struct SavedPaneOutputView: View {
    let host: SavedHost
    let workspace: SavedHostWorkspace
    let showsThreads: Bool
    let tabActions: ConnectionTabActions?
    private let terminal: SavedTerminalWorkspace
    @State private var fullscreenDestination: SavedTerminalDestination.ID?

    init(host: SavedHost, workspace: SavedHostWorkspace, session: RuwacSession, terminal: TerminalSelection,
         showsThreads: Bool = true, initialRoute: SavedHost? = nil, tabActions: ConnectionTabActions? = nil,
         dashboardSelection: DashboardJob? = nil) {
        self.host = host
        self.workspace = workspace
        self.showsThreads = showsThreads
        self.tabActions = tabActions
        self.terminal = workspace.terminal(.init(session: session, terminal: terminal), route: initialRoute,
                                           dashboardSelection: dashboardSelection)
    }

    var body: some View {
        let active = terminal.active
        if let memory = terminal.memories[active.id] {
            SavedTerminalPaneView(host: host, workspace: workspace, session: active.session, terminal: active.terminal,
                                  showsThreads: showsThreads, tabActions: tabActions, memory: memory,
                                  inventory: terminal.inventory, selectTerminal: terminal.select,
                                  fullscreenDestination: $fullscreenDestination)
                .id(active.id)
        }
    }
}

private struct SavedTerminalPaneView: View {
    let host: SavedHost
    let workspace: SavedHostWorkspace
    private var access: SavedHostAccess { workspace.access }
    let session: RuwacSession
    let terminal: TerminalSelection
    let showsThreads: Bool
    let tabActions: ConnectionTabActions?
    @Bindable var memory: SavedPaneMemory
    let inventory: SavedTerminalInventory
    let selectTerminal: (SavedTerminalDestination) -> Void
    @Binding var fullscreenDestination: SavedTerminalDestination.ID?
    private let deliveryJournal = TerminalDeliveryJournal()

    @Environment(PaneTranscripts.self) private var paneTranscripts
    @Environment(\.connectionTabActive) private var tabActive
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var drafting: Bool
    @State private var transport: SavedSSHTransport?
    @State private var job: TerminalJob?
    @State private var showingAttachment = false
    @State private var fullscreen = false
    @State private var fullscreenDraft = false
    @State private var passwordPrompt = false
    @State private var showingThreads = false
    @State private var showingSessions = false
    @State private var selectedSessionTerminal: SavedTerminalDestination?
    @State private var returningToFullscreen = false
    @State private var confirmingWindow = false
    @State private var windowRequest: WindowRequest?
    @State private var windowNote: String?
    @State private var didStart = false
    @State private var failure: String?
    @State private var checkedOutputAvailable = false
    @State private var proposed: ProposedInput?
    @State private var confirming = false
    @State private var reviewingImageSend = false
    @State private var showingKeyPreferences = false
    @AppStorage(TerminalKeyPreferences.storageKey) private var confirmedKeys = TerminalKeyPreferences.defaults
    @State private var pending: PendingInput?
    @State private var revision = 0

    @State private var dictation = PaneDictation()
    @State private var dictationNotice: String?
    @State private var transcriptReview: UUID?
    @State private var transcriptTarget: TerminalJob?

    private struct Refresh: Equatable {
        let revision: Int
        let foreground: Bool
    }

    private struct ProposedInput {
        let input: TerminalInput
        let target: TerminalJob
        var picker: TerminalPickerInput?
        var image: PaneImageReview?
    }

    private struct PendingInput: Identifiable {
        let id = UUID()
        let proposal: ProposedInput
        let transport: SavedSSHTransport
        let socket: String
    }

    private struct WindowRequest: Identifiable {
        enum Kind { case next, shell }
        let id = UUID()
        let kind: Kind
        let route: SavedHost
        let connection: SavedSSHTransport
    }

    private var canChangeConnection: Bool {
        pending == nil && windowRequest == nil &&
        !confirming && !reviewingImageSend && !passwordPrompt && tabActive && scenePhase == .active
    }

    private var canPickSession: Bool { transport != nil && canChangeConnection }

    private var inputEnabled: Bool {
        transport != nil && job?.acceptsInput == true && failure == nil &&
        memory.snapshot?.ended == false && memory.deliveryNotice == nil && pending == nil && windowRequest == nil && tabActive && scenePhase == .active &&
        transcriptReview == nil && dictation.phase == .idle && dictation.transcript.isEmpty
    }

    var body: some View {
        terminalSheets(paneScreen, inFullscreen: false)
    }

    private var paneScreen: some View {
        paneContent
        .navigationTitle(terminal.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ConnectionTabsMenu(actions: tabActions) {
                    suspendDictation()
                    drafting = false
                }
            }
            if memory.snapshot != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Reconnect", systemImage: "link", action: reconnect)
                        .disabled(!canChangeConnection)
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
        .task(id: tabActive && scenePhase == .active) {
            guard tabActive, scenePhase == .active, !didStart else { return }
            didStart = true
            if let current = access.current(for: host) { connect(current) }
            else if !access.requiresManualReconnect { reconnect() }
        }
        .task(id: Refresh(revision: revision, foreground: tabActive && scenePhase == .active)) {
            guard tabActive, scenePhase == .active, let transport else { return }
            await observe(using: transport)
        }
        .task(id: pending?.id) {
            guard let pending else { return }
            await deliver(pending)
        }
        .task(id: windowRequest?.id) {
            guard let windowRequest else { return }
            await openWindow(windowRequest)
        }
        .task(id: transcriptReview) {
            guard let transcriptReview else { return }
            await reviewDictationTarget(transcriptReview)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background || (phase != .active && dictation.phase != .authorizing) {
                suspendDictation()
            }
            if phase == .background {
                passwordPrompt = false
                access.disconnect()
                transport = nil
                job = nil
                checkedOutputAvailable = false
                fullscreenDestination = nil
                returningToFullscreen = false
            }
        }
        .onChange(of: tabActive) { _, active in
            if !active {
                suspendDictation()
                drafting = false
                fullscreen = false
                fullscreenDestination = nil
                returningToFullscreen = false
                selectedSessionTerminal = nil
                showingSessions = false
                showingThreads = false
                job = nil
                checkedOutputAvailable = false
                passwordPrompt = false
                confirming = false
                reviewingImageSend = false
                confirmingWindow = false
                proposed = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) {
            dictation.handleInterruption($0)
        }
        .onDisappear {
            suspendDictation()
            if let transcriptTarget {
                paneTranscripts.save(dictation.transcript, host: memory.observedHost ?? host, job: transcriptTarget)
            }
        }
        .sheet(isPresented: $showingSessions, onDismiss: finishSessions) { sessionsPicker }
        .sheet(isPresented: $showingThreads) {
            SavedThreadsView(host: host, workspace: workspace, tabActions: tabActions)
        }
        .alert("Open a new shell window?", isPresented: $confirmingWindow) {
            Button("Open New Window") { requestWindow(.shell) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Open a blank window in \(session.name) on \(host.login). The current terminal and its draft stay open.")
        }
        .confirmationDialog(confirmationPrompt, isPresented: presentation($confirming, inFullscreen: false),
                            titleVisibility: .visible) {
            Button(confirmationTitle, action: confirmSend)
            Button("Cancel", role: .cancel) { proposed = nil }
        } message: {
            Text(verbatim: confirmationDetails)
        }
        .onChange(of: fullscreen) { _, enabled in
            drafting = false
            suspendDictation()
            if !enabled { fullscreenDraft = false }
        }
        .onChange(of: canRestoreFullscreen, initial: true) { _, ready in
            if ready {
                fullscreenDestination = nil
                fullscreen = true
            }
        }
    }

    private var paneContent: some View {
        ZStack {
            if let snapshot = memory.snapshot {
                snapshotView(snapshot)
            } else if transport != nil {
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

    private func snapshotView(_ snapshot: PaneSnapshot) -> some View {
        SnapshotPresentation(title: terminal.title, snapshot: snapshot, isDemo: false, colors: $memory.colors,
                             fullscreen: $fullscreen, following: $memory.following,
                             refresh: refresh, statusOverride: outputStatus, canFollow: true,
                             canRefreshFullscreen: transport != nil, openSessions: openSessionsAction,
                             disconnectSSH: disconnectAction) { inFullscreen in
            terminalFooter(inFullscreen: inFullscreen)
        }
    }

    private var disconnectAction: (() -> Void)? {
        guard canPickSession else { return nil }
        return { disconnectByUser() }
    }

    @ViewBuilder private var sessionsPicker: some View {
        if let transport {
            SavedTerminalSessionsView(
                transport: SavedSSHTransport.PaneChannel(session: transport, socket: memory.observedHost?.socket ?? host.socket),
                                      current: .init(session: session, terminal: terminal),
                                      inventory: inventory) { destination in
                selectedSessionTerminal = destination
                showingSessions = false
            }
        }
    }
    private var openSessionsAction: (() -> Void)? {
        guard canPickSession else { return nil }
        return { showSessions(returnToFullscreen: true) }
    }

    private var canRestoreFullscreen: Bool {
        fullscreenDestination == SavedTerminalDestination(session: session, terminal: terminal).id &&
        memory.snapshot != nil && tabActive && scenePhase == .active && !showingSessions
    }


    @ViewBuilder
    private var dictationControls: some View {
        switch dictation.phase {
        case .idle where dictation.transcript.isEmpty:
            Button("Dictate on device", systemImage: "mic", action: beginDictation)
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
            Button("Finish Dictation", systemImage: "stop.circle") { dictation.stop() }
            Button("Cancel Dictation") { dictation.cancel() }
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
                .accessibilityIdentifier("dictation-transcript")
        }
        if let issue = dictation.issue {
            Text(issue).font(.footnote).foregroundStyle(.secondary)
        }
        if let dictationNotice { Text(dictationNotice).font(.footnote) }
    }

    private func beginDictation() {
        dictationNotice = nil
        transcriptReview = UUID()
    }

    private func suspendDictation() {
        transcriptReview = nil
        dictation.suspend()
    }

    private var canReviewDictation: Bool {
        transcriptReview == nil && transport != nil && job?.acceptsInput == true && memory.snapshot?.ended == false &&
        pending == nil && memory.deliveryNotice == nil && !confirming && !passwordPrompt && tabActive && scenePhase == .active
    }

    private func reviewDictationTarget(_ review: UUID) async {
        defer { if transcriptReview == review { transcriptReview = nil } }
        guard let target = job, let transport, dictation.phase == .idle, tabActive, scenePhase == .active else { return }
        let recording = dictation
        let client = RuwacClient(transport: SavedSSHTransport.PaneChannel(
            session: transport, socket: memory.observedHost?.socket ?? host.socket
        ))
        do {
            try await client.verify(target, session: session, pane: terminal.pane)
            try Task.checkCancellation()
            guard transcriptReview == review, tabActive, scenePhase == .active, recording === dictation,
                  job == target, memory.snapshot?.ended == false else { return }
            dictationNotice = nil
            if recording.transcript.isEmpty {
                await recording.start()
            } else {
                memory.draft = try PaneSpeechText.append(recording.transcript, to: memory.draft)
                recording.discardTranscript()
            }
        } catch {
            if transcriptReview == review && !Task.isCancelled { dictationNotice = error.localizedDescription }
        }
    }

    private var confirmationTitle: String {
        if proposed?.image != nil {
            return proposed?.input.draft == nil ? "Attach PNG and Send Enter" : "Attach PNG, Paste and Send Enter"
        }
        if proposed?.picker?.key == .enter { return "Choose" }
        if case .key(let key) = proposed?.input { return "Send \(key.label)" }
        if case .text(_, false) = proposed?.input { return "Paste Without Enter" }
        return "Paste and Send Enter"
    }

    private var confirmationPrompt: String {
        proposed?.picker?.key == .enter ? "Choose this option?" : "Send to this terminal?"
    }

    private var confirmationDetails: String {
        guard let proposed, let foreground = proposed.target.foreground else { return "" }
        let process = "\(terminal.title)\n\(foreground.command) (PID \(foreground.pid))"
        let destination = foreground.cwd.map { process + "\n" + $0 } ?? process
        let text = proposed.picker?.title ?? proposed.input.draft
        let image: String? = proposed.image.map { "\($0.image.width) × \($0.image.height) PNG" }
        return [destination, image, text].compactMap { $0 }.joined(separator: "\n\n")
    }

    private var outputStatus: LocalizedStringKey {
        if transport == nil { return "Disconnected · Last output" }
        if job?.acceptsInput == true { return memory.live ? "Live output · Connected" : "Auto-refresh paused · Connected" }
        return "Live snapshot · Read-only"
    }

    private func presentation(_ value: Binding<Bool>, inFullscreen: Bool) -> Binding<Bool> {
        Binding {
            fullscreen == inFullscreen && value.wrappedValue
        } set: { update in
            if fullscreen == inFullscreen { value.wrappedValue = update }
        }
    }

    private func terminalSheets<Content: View>(_ content: Content, inFullscreen: Bool) -> some View {
        content
        .sheet(isPresented: presentation($passwordPrompt, inFullscreen: inFullscreen)) {
            SSHPasswordSheet(host: host, connect: connect)
        }
        .sheet(isPresented: presentation($reviewingImageSend, inFullscreen: inFullscreen),
               onDismiss: { proposed = nil }) {
            terminalInputReview(forImage: true)
        }
        .sheet(isPresented: presentation($showingKeyPreferences, inFullscreen: inFullscreen)) {
            NavigationStack { TerminalKeyPreferences() }
        }
        .sheet(isPresented: presentation($showingAttachment, inFullscreen: inFullscreen)) {
            if let route = memory.observedHost, !route.socket.isEmpty, let job, let transport {
                NavigationStack {
                    PaneImageComposer(host: route, session: session, pane: terminal.pane, paneTitle: terminal.title,
                                      job: job, transport: transport,
                                      selected: $memory.selectedImage) { review in
                        memory.reviewedImage = review
                    }
                }
            } else {
                ContentUnavailableView("Reconnect to Attach an Image", systemImage: "network.slash")
            }
        }
    }

    private func terminalInputReview(forImage: Bool) -> some View {
        NavigationStack {
            ScrollView {
                Text(verbatim: confirmationDetails)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .safeAreaInset(edge: .bottom) {
                if forImage {
                    reviewApproval {
                        confirming = false
                        reviewingImageSend = false
                    }
                    .buttonStyle(.borderedProminent)
                    .padding()
                }
            }
            .navigationTitle(confirmationPrompt)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        confirming = false
                        reviewingImageSend = false
                    }
                }
                if !forImage {
                    ToolbarItem(placement: .confirmationAction) {
                        reviewApproval { confirming = false }
                    }
                }
            }
        }
    }

    private func reviewApproval(onApproval: @escaping () -> Void) -> some View {
        Button(confirmationTitle) {
            confirmSend()
            onApproval()
        }
        .disabled(!inputEnabled || job != proposed?.target)
    }

    @ViewBuilder private func terminalFooter(inFullscreen: Bool) -> some View {
        if inFullscreen {
            terminalSheets(controls(inFullscreen: true), inFullscreen: true)
                .sheet(isPresented: presentation($confirming, inFullscreen: true),
                       onDismiss: { proposed = nil }) {
                    terminalInputReview(forImage: false)
                }
        } else {
            controls(inFullscreen: false)
        }
    }

    private func controls(inFullscreen: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let failure {
                Text(failure).font(.footnote).foregroundStyle(.secondary)
            }
            if let deliveryNotice = memory.deliveryNotice {
                Text(deliveryNotice).font(.footnote)
                Button("I checked the terminal", action: clearReviewedDelivery)
                    .disabled(!checkedOutputAvailable || transport == nil || job?.acceptsInput != true || pending != nil)
            }
            if let windowNote { Text(verbatim: windowNote).font(.footnote).foregroundStyle(.secondary) }
            if memory.unconfirmedWindow && windowRequest == nil {
                Button("I checked Sessions") { memory.unconfirmedWindow = false; windowNote = nil }
            }
            if inFullscreen && transport == nil {
                Button("Reconnect SSH", systemImage: "link", action: reconnect)
                    .buttonStyle(.bordered)
                    .disabled(!canChangeConnection)
            }
            if !inFullscreen {
                HStack {
                    Menu("Windows", systemImage: "rectangle.on.rectangle") {
                        Button("Next Window") { requestWindow(.next) }
                        Button("New Window") { confirmingWindow = true }
                            .disabled(memory.unconfirmedWindow)
                    }
                    .labelStyle(.iconOnly)
                    .disabled(!canPickSession || memory.observedHost?.socket.isEmpty != false)
                    Button("Sessions", systemImage: "rectangle.stack") { showSessions() }
                        .disabled(!canPickSession)
                        .accessibilityIdentifier("terminal-sessions")
                    if memory.snapshot?.ended == false {
                        Toggle("Auto-refresh output", isOn: $memory.live)
                            .font(.footnote)
                            .onChange(of: memory.live) { _, _ in refresh() }
                    }
                }
            }
            if inFullscreen && memory.snapshot?.ended == false && !fullscreenDraft &&
               (job?.acceptsInput == true || !memory.draft.isEmpty || memory.reviewedImage != nil || !dictation.transcript.isEmpty) {
                HStack {
                    Button("Review draft", systemImage: "square.and.pencil") { fullscreenDraft = true }
                    if dictation.phase == .idle && dictation.transcript.isEmpty {
                        Button("Dictate on device", systemImage: "mic") {
                            fullscreenDraft = true
                            beginDictation()
                        }
                        .disabled(!canReviewDictation)
                    }
                }
            }
            if memory.snapshot?.ended == false && (!inFullscreen || fullscreenDraft) {
                if inFullscreen {
                    Button("Hide draft", systemImage: "keyboard.chevron.compact.down") {
                        drafting = false
                        suspendDictation()
                        fullscreenDraft = false
                    }
                }
                pickerControls
                if job?.acceptsInput == true || !memory.draft.isEmpty || memory.reviewedImage != nil ||
                   !dictation.transcript.isEmpty || dictation.phase != .idle {
                    TextField("Terminal input", text: $memory.draft, axis: .vertical)
                        .focused($drafting)
                        .lineLimit(1...4)
                        .textFieldStyle(.roundedBorder)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                        .simultaneousGesture(TapGesture().onEnded { drafting = true })
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .disabled(pending != nil)
                        .accessibilityIdentifier("terminal-draft")
                    dictationControls
                    if let image = memory.reviewedImage?.image {
                        HStack {
                            Label("\(image.width) × \(image.height) PNG ready", systemImage: "photo")
                                .font(.footnote)
                            Spacer()
                            Button("Remove Image", systemImage: "xmark.circle") {
                                memory.reviewedImage = nil
                                memory.selectedImage = nil
                            }
                            .labelStyle(.iconOnly)
                            .disabled(pending != nil)
                        }
                    }
                    HStack {
                        Button("Send to terminal", action: proposeDraft)
                            .buttonStyle(.borderedProminent)
                            .disabled(!inputEnabled || draftInput == nil ||
                                      memory.reviewedImage.map { $0.agent.process != job } == true)
                        Button("Enter") { propose(.key(.enter)) }
                            .buttonStyle(.bordered)
                            .disabled(!inputEnabled)
                        Button("Attach Image", systemImage: "photo.badge.plus") {
                            suspendDictation()
                            drafting = false
                            showingAttachment = true
                        }
                            .labelStyle(.iconOnly)
                            .disabled(!inputEnabled || memory.observedHost?.socket.isEmpty != false)
                        Menu("Keys") {
                            Button("Terminal Key Confirmations") { showingKeyPreferences = true }
                            Button("Paste without Enter") { propose(.text(memory.draft, sendEnter: false)) }
                                .disabled(!inputEnabled || TerminalInput.bracketed(memory.draft) == nil)
                            Section("Terminal keys") {
                                ForEach(TerminalKey.allCases.filter { $0 != .enter && ($0 != .ctrlS || isClaude) }) { key in
                                    Button(key == .help ? "? · Agent help" : key.label) { propose(.key(key)) }
                                        .disabled(!inputEnabled)
                                }
                            }
                            if isClaude || agentName?.contains("codex") == true {
                                Section(isClaude ? "Claude Code commands" : "Codex commands") {
                                    ForEach(isClaude ? ["/status", "/usage", "/model", "/effort"] : ["/status", "/model"],
                                            id: \.self) { command in
                                        Button(command) { propose(.text(command)) }
                                            .disabled(!inputEnabled)
                                    }
                                }
                            }
                        }
                        .menuOrder(.fixed)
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

    private func showSessions(returnToFullscreen: Bool = false) {
        guard canPickSession else { return }
        suspendDictation()
        drafting = false
        returningToFullscreen = returnToFullscreen
        selectedSessionTerminal = nil
        showingSessions = true
    }

    private func finishSessions() {
        let selection = selectedSessionTerminal
        let returnToFullscreen = returningToFullscreen
        selectedSessionTerminal = nil
        returningToFullscreen = false
        guard tabActive, scenePhase == .active else { return }
        if returnToFullscreen {
            fullscreenDestination = (selection ?? SavedTerminalDestination(session: session, terminal: terminal)).id
        }
        if let selection { selectTerminal(selection) }
    }

    private func reconnect() {
        guard canChangeConnection else { return }
        suspendDictation()
        if let saved = SavedHostPassword.connection(for: host) {
            connect(saved)
        } else if host.auth == .password {
            passwordPrompt = true
        } else {
            do { connect(.init(host: host, credential: .phoneKey(try PhoneSSHKey.load()))) }
            catch { disconnect(error) }
        }
    }

    private func connect(_ connected: SavedSSHTransport) {
        suspendDictation()
        failure = nil
        job = nil
        checkedOutputAvailable = false
        access.remember(connected)
        transport = connected
        revision += 1
    }

    private func disconnectByUser() {
        guard canPickSession else { return }
        drafting = false
        access.disconnect(byUser: true)
        disconnect()
    }

    private func disconnect(_ error: (any Error)? = nil) {
        suspendDictation()
        failure = error?.localizedDescription
        if let transport, access.current(for: host) === transport { access.disconnect() }
        transport = nil
        job = nil
        checkedOutputAvailable = false
        revision += 1
    }

    private func requestWindow(_ kind: WindowRequest.Kind) {
        guard canPickSession, let route = memory.observedHost, !route.socket.isEmpty, let transport else { return }
        if case .shell = kind, memory.unconfirmedWindow { return }
        suspendDictation()
        drafting = false
        windowNote = nil
        windowRequest = WindowRequest(kind: kind, route: route, connection: transport)
    }

    private func openWindow(_ request: WindowRequest) async {
        defer { if windowRequest?.id == request.id { windowRequest = nil } }
        do {
            switch request.kind {
            case .next:
                let client = RuwacClient(transport: SavedSSHTransport.PaneChannel(session: request.connection,
                                                                                 socket: request.route.socket))
                guard let (pane, title) = try await client.nextWindow(in: session, from: terminal.pane) else {
                    windowNote = "No other window in this session."
                    return
                }
                try Task.checkCancellation()
                selectTerminal(.init(session: session, terminal: TerminalSelection(pane: pane, title: title)))
            case .shell:
                let client = RuwacClient(transport: try request.connection.shellWindowTransport(on: request.route))
                memory.unconfirmedWindow = true
                let pane = try await client.createShellWindow(in: session, from: terminal.pane, operation: request.id)
                try Task.checkCancellation()
                memory.unconfirmedWindow = false
                selectTerminal(.init(session: session, terminal: TerminalSelection(pane: pane, title: "New Shell")))
            }
        } catch {
            if let error = error as? WindowNavigationError, case .changed = error {
                memory.unconfirmedWindow = false
            }
            if !Task.isCancelled { windowNote = error.localizedDescription }
        }
    }

    private func refresh() {
        if transport == nil { reconnect() } else { revision += 1 }
    }

    private func observe(using active: SavedSSHTransport) async {
        do {
            let route: SavedHost
            if let observedHost = memory.observedHost {
                route = observedHost
            } else {
                route = try await active.resolvedPaneHost()
                try Task.checkCancellation()
                guard transport === active else { return }
                memory.observedHost = route
            }
            let client = RuwacClient(transport: SavedSSHTransport.PaneChannel(session: active, socket: route.socket))
            let first = try await client.snapshot(of: terminal.pane, format: .ansi)
            try Task.checkCancellation()
            guard transport === active else { return }
            guard !first.ended, !terminal.pane.ended else {
                suspendDictation()
                memory.snapshot = first
                job = nil
                return
            }

            if job == nil {
                do {
                    let current = try await client.terminalJob(session: session, pane: terminal.pane)
                    try Task.checkCancellation()
                    guard transport === active else { return }
                    try memory.dashboardSelection?.verifySelection(current)
                    if let identity = memory.identity, !current.sameProcess(as: identity) { throw TerminalInputError.processReplaced }
                    if current.acceptsInput {
                        if let restored = paneTranscripts.restoredTranscript(host: route, previous: transcriptTarget,
                                                                             current: current, pending: dictation.transcript) {
                            dictation.cancel()
                            dictationNotice = nil
                            dictation = PaneDictation(transcript: restored)
                        }
                        transcriptTarget = current
                        memory.identity = current
                        job = current
                        if memory.deliveryNotice == nil {
                            do {
                                if try deliveryJournal.isPending(host: route, job: current) {
                                    memory.deliveryNotice = TerminalDeliveryJournal.Failure.pending.localizedDescription
                                }
                            } catch {
                                memory.deliveryNotice = error.localizedDescription
                            }
                        }
                    }
                } catch let error as RPCError where error.code == "METHOD_NOT_FOUND" {
                    // Legacy engines still support safe read-only snapshots.
                }
            }

            let subscription = memory.live ? try? active.outputEvents(socket: route.socket) : nil
            defer { subscription?.cancel() }
            var refresh = OutputRefreshSchedule(subscription)
            try Task.checkCancellation()
            guard transport === active else { return }
            memory.snapshot = first
            checkedOutputAvailable = memory.deliveryNotice != nil
            while memory.live {
                try await refresh.wait()
                let next = try await client.snapshot(of: terminal.pane, format: .ansi)
                try Task.checkCancellation()
                guard transport === active else { return }
                if next.text != memory.snapshot?.text || next.ended != memory.snapshot?.ended || next.format != memory.snapshot?.format {
                    memory.snapshot = next
                }
                if next.ended {
                    suspendDictation()
                    job = nil
                    return
                }
            }
        } catch {
            if !Task.isCancelled, transport === active { disconnect(error) }
        }
    }

    @ViewBuilder private var pickerControls: some View {
        if let snapshot = memory.snapshot, let agentName,
           let provider: ThreadProvider = agentName.contains("claude") ? .claude :
               (agentName.contains("codex") ? .codex : nil) {
            let plainText = TerminalOutput(snapshot.text, format: snapshot.format).plainText
            let options = TerminalPickerChoices.choices(plainText, provider: provider)
            if !options.isEmpty {
                Menu("Picker Options", systemImage: "list.bullet") {
                    ForEach(options) { choice in
                        Button {
                            if let input = TerminalPickerChoices.input(for: choice, in: options, snapshot: snapshot) {
                                propose(.key(input.key), picker: input)
                            }
                        } label: {
                            Label(choice.title, systemImage: choice.highlighted ? "checkmark.circle.fill" : "circle")
                        }
                    }
                }
                .disabled(!inputEnabled)
            }
        }
    }

    private var agentName: String? { job?.foreground?.command.lowercased() }
    private var isClaude: Bool { agentName?.contains("claude") == true }

    private var draftInput: TerminalInput? {
        if TerminalInput.bracketed(memory.draft) != nil { return .text(memory.draft) }
        if memory.draft.isEmpty, memory.reviewedImage != nil { return .key(.enter) }
        return nil
    }

    private func proposeDraft() {
        guard inputEnabled, let job, let draftInput else { return }
        let image = memory.reviewedImage
        guard image.map({ $0.agent.process == job }) != false else { return }
        proposed = ProposedInput(input: draftInput, target: job, image: image)
        if image == nil {
            confirming = true
        } else {
            drafting = false
            reviewingImageSend = true
        }
    }

    private func propose(_ input: TerminalInput, picker: TerminalPickerInput? = nil) {
        guard inputEnabled, let job else { return }
        proposed = ProposedInput(input: input, target: job, picker: picker)
        if case .key(let key) = input, picker?.key != .enter, !TerminalKeyPreferences.keys(in: confirmedKeys).contains(key) {
            confirmSend()
        } else {
            confirming = true
        }
    }

    private func confirmSend() {
        guard inputEnabled, let proposed, job == proposed.target, let transport else { return }
        pending = PendingInput(proposal: proposed, transport: transport, socket: memory.observedHost?.socket ?? host.socket)
        self.proposed = nil
    }

    private func clearReviewedDelivery() {
        guard checkedOutputAvailable, pending == nil, transport != nil, let job, job.acceptsInput else { return }
        do {
            try deliveryJournal.clear(host: memory.observedHost ?? host, job: job)
            memory.deliveryNotice = nil
        } catch {
            memory.deliveryNotice = error.localizedDescription
        }
    }

    private func requireDraftInspection(_ message: String) {
        memory.deliveryNotice = message
        job = nil
        checkedOutputAvailable = false
        if transport != nil { refresh() }
    }

    private func deliver(_ action: PendingInput) async {
        let client = RuwacClient(transport: SavedSSHTransport.PaneChannel(
            session: action.transport, socket: action.socket, allowsTerminalInput: true
        ))
        defer { pending = nil }
        var imageWasObserved = false
        var marker: URL?
        do {
            try await client.verify(action.proposal.target, session: session, pane: terminal.pane)
            try Task.checkCancellation()
            guard transport === action.transport, tabActive, scenePhase == .active else { return }
            var route = host
            route.socket = action.socket
            marker = try deliveryJournal.begin(host: route, job: action.proposal.target)
            if let image = action.proposal.image {
                guard image.host.socket.utf8.elementsEqual(action.socket.utf8),
                      image.agent.process == action.proposal.target else { throw TerminalInputError.targetChanged }
                let receipt: PaneImageReceipt
                do {
                    receipt = try await action.transport.attachReviewedImage(image, session: session, pane: terminal.pane)
                } catch PaneImageError.uncertain {
                    memory.reviewedImage = nil
                    requireDraftInspection(ImageDraftInspection.uncertain.message)
                    return
                }
                memory.reviewedImage = nil
                guard receipt.observed else {
                    requireDraftInspection(ImageDraftInspection.queued.message)
                    return
                }
                if memory.selectedImage?.id == image.image.id { memory.selectedImage = nil }
                imageWasObserved = true
                try Task.checkCancellation()
            }
            if let picker = action.proposal.picker {
                try await client.submitPicker(picker, to: action.proposal.target, session: session, pane: terminal.pane)
            } else {
                try await client.submit(action.proposal.input, to: action.proposal.target, session: session, pane: terminal.pane)
            }
            if let sent = action.proposal.input.draft, sent.utf8.elementsEqual(memory.draft.utf8) { memory.draft = "" }
            if let marker { try deliveryJournal.clear(marker) }
            if transport != nil { refresh() }
        } catch let error as TerminalDeliveryJournal.Failure {
            requireDraftInspection(error.localizedDescription)
        } catch let error as TerminalInputError where !error.requiresDraftInspection && !imageWasObserved {
            do {
                if let marker { try deliveryJournal.clear(marker) }
                if transport === action.transport { disconnect(error) }
            } catch {
                requireDraftInspection(error.localizedDescription)
            }
        } catch {
            if let inputError = error as? TerminalInputError, inputError.requiresDraftInspection {
                requireDraftInspection(inputError.localizedDescription)
            } else if imageWasObserved {
                requireDraftInspection("The PNG was observed in the remote draft. Review that draft before trying again.")
            } else if marker != nil {
                requireDraftInspection(TerminalDeliveryJournal.Failure.pending.localizedDescription)
            } else if transport === action.transport && !Task.isCancelled {
                disconnect(error)
            }
        }
    }
}
