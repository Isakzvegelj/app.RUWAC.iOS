import SwiftUI

struct SavedHostRouteCheck: View {
    let host: SavedHost
    @Environment(\.scenePhase) private var scenePhase
    @State private var request: UUID?
    @State private var result: String?

    var body: some View {
        Button("Check SSH Route", systemImage: "network") {
            result = nil
            request = UUID()
        }
        .disabled(request != nil || scenePhase != .active)
        .task(id: request) {
            if let request { await check(request) }
        }
        .onDisappear { request = nil }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { request = nil }
        }
        if request != nil {
            ProgressView("Checking SSH Route…")
        }
        if let result {
            Text(verbatim: result)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("ssh-route-result")
        }
    }

    private func check(_ id: UUID) async {
        defer { if request == id { request = nil } }
        do {
            try await SavedSSHTransport.checkRoute(for: host)
            guard !Task.isCancelled, request == id else { return }
            result = "Last route check verified the saved SSH host key."
        } catch {
            guard !Task.isCancelled, request == id else { return }
            result = error.localizedDescription
        }
    }
}
