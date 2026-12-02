import SwiftUI

@MainActor
final class SavedHostAccess {
    private var transport: SavedSSHTransport?

    func current(for host: SavedHost) -> SavedSSHTransport? {
        guard transport?.host == host else { return nil }
        return transport
    }

    func remember(_ connected: SavedSSHTransport) {
        guard transport !== connected else { return }
        transport?.disconnect()
        transport = connected
    }

    func forget(_ failed: SavedSSHTransport, after error: any Error) {
        guard transport === failed, (error as? SavedSSHError)?.requiresReconnect == true else { return }
        disconnect()
    }

    func disconnect() {
        transport?.disconnect()
        transport = nil
    }
}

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
    let loadValue: (RuwacClient) async throws -> Value
    @ViewBuilder let content: (Value, @escaping () -> Void) -> Content
    @Environment(\.scenePhase) private var scenePhase
    @State private var phase = Phase.ready
    @State private var request: Request?
    @State private var askingForPassword = false
    @State private var didStart = false

    var body: some View {
        Group {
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
        .task {
            guard !didStart else { return }
            didStart = true
            discover()
        }
        .task(id: request?.id) {
            guard let request else { return }
            await load(request)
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
            SSHPasswordSheet(login: host.login) { start(.init(host: host, credential: .password($0))) }
        }
    }

    private func discover() {
        if let current = access.current(for: host) {
            start(current)
        } else if host.auth == .password {
            askingForPassword = true
        } else {
            do { start(.init(host: host, credential: .phoneKey(try PhoneSSHKey.load()))) }
            catch { phase = .failed(error.localizedDescription) }
        }
    }

    private func start(_ transport: SavedSSHTransport) {
        phase = .loading
        request = Request(transport: transport)
    }

    private func cancel() {
        if request != nil { phase = .ready }
        request = nil
    }

    private func load(_ pending: Request) async {
        defer { if request?.id == pending.id { request = nil } }
        do {
            let client = RuwacClient(transport: pending.transport)
            let value = try await loadValue(client)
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
