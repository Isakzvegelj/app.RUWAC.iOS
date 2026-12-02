@MainActor
final class SavedHostAccess {
    private var transport: SavedSSHTransport?
    private(set) var requiresManualReconnect = false

    func current(for host: SavedHost) -> SavedSSHTransport? {
        guard let transport, HostTabIdentity(transport.host) == HostTabIdentity(host) else { return nil }
        return transport
    }

    func remember(_ connected: SavedSSHTransport) {
        requiresManualReconnect = false
        guard transport !== connected else { return }
        transport?.disconnect()
        transport = connected
    }

    func forget(_ failed: SavedSSHTransport, after error: any Error) {
        guard transport === failed, (error as? SavedSSHError)?.requiresReconnect == true else { return }
        disconnect()
    }

    func disconnect(byUser: Bool = false) {
        if byUser { requiresManualReconnect = true }
        transport?.disconnect()
        transport = nil
    }
}
