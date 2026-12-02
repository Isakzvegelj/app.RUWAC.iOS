import SwiftUI

struct SavedHostRead<Value, Content: View>: View {
    private enum Phase {
        case ready, loading, loaded(Value), failed(String)
    }

    private struct Request: Identifiable {
        let id = UUID()
        let transport: SavedSSHTransport
    }

    let host: SavedHost
    let access: SavedHostAccess
    let title: String
    let loadTitle: LocalizedStringKey
    let loadingTitle: LocalizedStringKey
    let failureTitle: LocalizedStringKey
    let loadValue: (SavedSSHTransport) async throws -> Value
    @ViewBuilder let content: (Value, @escaping () -> Void) -> Content
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.connectionTabActive) private var tabActive
    @State private var phase = Phase.ready
    @State private var request: Request?
    @State private var loadTask: Task<Void, Never>?
    @State private var askingForPassword = false
    @State private var didStart = false

    var body: some View {
        ZStack {
            switch phase {
            case .ready:
                ContentUnavailableView {
                    Label(title, systemImage: "terminal")
                } actions: {
                    Button(loadTitle, action: discover)
                }
            case .loading:
                VStack(spacing: 16) {
                    ProgressView(loadingTitle)
                    Button("Cancel Discovery") { cancel() }
                }
            case .loaded(let value):
                content(value, discover)
            case .failed(let message):
                ContentUnavailableView {
                    Label(failureTitle, systemImage: "exclamationmark.circle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Retry", action: discover)
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !didStart, tabActive else { return }
            didStart = true
            if !access.requiresManualReconnect { discover() }
        }
        .onChange(of: tabActive) { _, active in
            if !active {
                askingForPassword = false
                cancel()
            }
        }
        .onDisappear(perform: cancel)
        .onChange(of: scenePhase) { _, activePhase in
            if activePhase == .background {
                request?.transport.disconnect()
                cancel()
                access.disconnect()
            }
        }
        .sheet(isPresented: $askingForPassword) {
            SSHPasswordSheet(host: host, connect: start)
        }
    }

    private func discover() {
        if let current = access.current(for: host) {
            start(current)
        } else if let saved = SavedHostPassword.connection(for: host) {
            start(saved)
        } else if host.auth == .password {
            askingForPassword = true
        } else {
            do { start(.init(host: host, credential: .phoneKey(try PhoneSSHKey.load()))) }
            catch { phase = .failed(error.localizedDescription) }
        }
    }

    private func start(_ transport: SavedSSHTransport) {
        loadTask?.cancel()
        let pending = Request(transport: transport)
        phase = .loading
        request = pending
        loadTask = Task { await load(pending) }
    }

    private func cancel() {
        loadTask?.cancel()
        loadTask = nil
        if request != nil { phase = .ready }
        request = nil
    }

    private func load(_ pending: Request) async {
        defer {
            if request?.id == pending.id {
                request = nil
                loadTask = nil
            }
        }
        do {
            let value = try await loadValue(pending.transport)
            try Task.checkCancellation()
            guard request?.id == pending.id else { return }
            access.remember(pending.transport)
            phase = .loaded(value)
        } catch {
            guard !Task.isCancelled, request?.id == pending.id else { return }
            access.forget(pending.transport, after: error)
            phase = .failed(error.localizedDescription)
        }
    }
}
