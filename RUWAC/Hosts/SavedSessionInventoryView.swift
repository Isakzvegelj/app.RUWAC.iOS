import SwiftUI

struct SavedSessionInventoryView: View {
    private enum Phase {
        case ready, loading, loaded([SessionWindow]), failed(String)
    }

    private struct Request: Identifiable {
        let id = UUID()
        let credential: SSHCredential
    }

    let host: SavedHost
    let session: RuwacSession
    @State private var phase = Phase.ready
    @State private var request: Request?
    @State private var askingForPassword = false
    @State private var didStart = false

    var body: some View {
        Group {
            switch phase {
            case .ready:
                ContentUnavailableView {
                    Label("Session Inventory", systemImage: "rectangle.stack")
                } actions: {
                    Button("Load Windows and Panes", action: discover)
                }
            case .loading:
                VStack(spacing: 16) {
                    ProgressView("Loading Windows and Panes…")
                    Button("Cancel Discovery") { cancel() }
                }
            case .loaded(let windows):
                inventory(windows)
            case .failed(let message):
                ContentUnavailableView {
                    Label("Couldn’t Load Inventory", systemImage: "exclamationmark.circle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Retry", action: discover)
                }
            }
        }
        .navigationTitle(session.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if case .loaded = phase {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Refresh Inventory", systemImage: "arrow.clockwise", action: discover)
                }
            }
        }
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
        .sheet(isPresented: $askingForPassword) {
            SSHPasswordSheet(login: host.login) { start(.password($0)) }
        }
    }

    private func inventory(_ windows: [SessionWindow]) -> some View {
        List {
            if windows.isEmpty {
                ContentUnavailableView("No Windows or Panes", systemImage: "rectangle.stack")
            }
            ForEach(windows) { window in
                Section {
                    ForEach(Array(window.panes.enumerated()), id: \.element.id) { index, pane in
                        LabeledContent("Pane \(index + 1)", value: pane.ended ? "Ended" : "Running")
                            .accessibilityIdentifier(pane.id)
                    }
                } header: {
                    let isUnnamed = window.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    Text(verbatim: isUnnamed ? window.id : window.name)
                }
            }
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
            let windows = try await client.inventory(in: session)
            try Task.checkCancellation()
            if request?.id == pending.id { phase = .loaded(windows) }
        } catch {
            if !Task.isCancelled, request?.id == pending.id { phase = .failed(error.localizedDescription) }
        }
    }
}
