import SwiftUI

struct SavedHostRead<Value, Content: View>: View {
    private enum Phase {
        case ready, loading, loaded(Value), failed(String)
    }

    private struct Request: Identifiable {
        let id = UUID()
        let credential: SSHCredential
    }

    let host: SavedHost
    let title: String
    let loadTitle: LocalizedStringKey
    let loadingTitle: LocalizedStringKey
    let failureTitle: LocalizedStringKey
    let loadValue: (RuwacClient) async throws -> Value
    @ViewBuilder let content: (Value, @escaping () -> Void) -> Content
    @Environment(\.connectionTabActive) private var tabActive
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
        .onChange(of: tabActive) { _, active in
            if !active {
                askingForPassword = false
                cancel()
            }
        }
        .onDisappear(perform: cancel)
        .sheet(isPresented: $askingForPassword) {
            SSHPasswordSheet(login: host.login) { start(.password($0)) }
        }
    }

    private func discover() {
        if host.auth == .password {
            askingForPassword = true
        } else {
            do { start(.phoneKey(try PhoneSSHKey.load())) }
            catch { phase = .failed(error.localizedDescription) }
        }
    }

    private func start(_ credential: SSHCredential) {
        phase = .loading
        request = Request(credential: credential)
    }

    private func cancel() {
        if request != nil { phase = .ready }
        request = nil
    }

    private func load(_ pending: Request) async {
        defer { if request?.id == pending.id { request = nil } }
        do {
            let client = RuwacClient(transport: SavedSSHTransport(host: host, credential: pending.credential))
            let value = try await loadValue(client)
            try Task.checkCancellation()
            if request?.id == pending.id { phase = .loaded(value) }
        } catch {
            if !Task.isCancelled, request?.id == pending.id { phase = .failed(error.localizedDescription) }
        }
    }
}
