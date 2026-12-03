import Foundation

struct ReviewedThreadPicker: Identifiable {
    let id = UUID()
    let provider: ThreadProvider
    let session: RuwacSession
    let route: SavedHost
    private let transport: SavedSSHTransport.PaneChannel

    init(provider: ThreadProvider, session: RuwacSession, connection: SavedSSHTransport,
         startedDaemonRoute: SavedHost? = nil) async throws {
        let route: SavedHost
        if let startedDaemonRoute {
            route = startedDaemonRoute
        } else {
            route = try await connection.resolvedPaneHost()
        }
        guard !route.socket.isEmpty else { throw ThreadPickerError.unknownRoute }
        let transport = try connection.pickerTransport(on: route)
        let available = try await RuwacClient(transport: transport).sessions()
        guard available.contains(where: { $0.id == session.id }) else { throw ThreadPickerError.sessionChanged }
        self.provider = provider
        self.session = session
        self.route = route
        self.transport = transport
    }

    func open() async throws -> RuwacPane {
        try await RuwacClient(transport: transport).openThreadPicker(provider, in: session, operation: id)
    }
}
