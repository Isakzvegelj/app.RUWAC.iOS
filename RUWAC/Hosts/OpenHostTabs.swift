import Foundation

struct OpenHostTabs {
    private(set) var ids: [String] = []

    static func titles(for hosts: [SavedHost]) -> [String: String] {
        var titles = Dictionary(uniqueKeysWithValues: hosts.map { ($0.id, $0.name) })
        func distinguish(_ detail: (SavedHost) -> String) {
            let groups = Dictionary(grouping: hosts) { titles[$0.id] }
            for group in groups.values where group.count > 1 {
                for host in group {
                    titles[host.id, default: host.name] += " · " + detail(host)
                }
            }
        }
        distinguish { $0.login }
        distinguish { $0.socket.isEmpty ? "Default socket" : $0.socket }
        distinguish { $0.id }
        return titles
    }

    mutating func open(_ id: String) {
        if !ids.contains(id) { ids.append(id) }
    }

    mutating func close(_ id: String) -> String? {
        guard let index = ids.firstIndex(of: id) else { return nil }
        ids.remove(at: index)
        return ids.isEmpty ? nil : ids[min(index, ids.count - 1)]
    }

    @discardableResult
    mutating func retain(_ available: [String], selecting selected: String? = nil) -> String? {
        let saved = Set(available)
        let next = selected.flatMap { id -> String? in
            if saved.contains(id) { return id }
            guard let index = ids.firstIndex(of: id) else { return nil }
            return ids[index...].first(where: saved.contains) ?? ids[..<index].last(where: saved.contains)
        }
        ids.removeAll { !saved.contains($0) }
        return next
    }
}
