import Foundation

@MainActor
final class SavedThreadCache {
    struct Filter: Hashable {
        let provider: ThreadProvider
        let query: Data
        let includesInternal: Bool

        init(provider: ThreadProvider, query: String, includesInternal: Bool) {
            self.provider = provider
            self.query = Data(query.utf8)
            self.includesInternal = includesInternal
        }
    }

    struct Page {
        let rows: [SavedThread]
        let nextOffset: Int?
        let warning: String?
    }

    private struct Entry {
        let filter: Filter
        let page: Page
        let received: ContinuousClock.Instant
    }

    private weak var connection: SavedSSHTransport?
    private var entries: [Entry] = []

    func recent(_ filter: Filter, on transport: SavedSSHTransport) -> Page? {
        use(transport)
        let now = ContinuousClock.now
        entries.removeAll { $0.received.duration(to: now) >= .seconds(60) }
        guard let index = entries.firstIndex(where: { $0.filter == filter }) else { return nil }
        let entry = entries.remove(at: index)
        entries.append(entry)
        return entry.page
    }

    func remember(_ page: Page, for filter: Filter, on transport: SavedSSHTransport) {
        use(transport)
        entries.removeAll { $0.filter == filter }
        entries.append(Entry(filter: filter, page: page, received: .now))
        if entries.count > 8 { entries.removeFirst() }
    }

    private func use(_ transport: SavedSSHTransport) {
        guard connection !== transport else { return }
        connection = transport
        entries.removeAll()
    }
}
