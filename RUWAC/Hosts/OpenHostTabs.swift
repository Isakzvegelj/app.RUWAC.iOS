import Foundation
import SwiftUI

private struct ConnectionTabActiveKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var connectionTabActive: Bool {
        get { self[ConnectionTabActiveKey.self] }
        set { self[ConnectionTabActiveKey.self] = newValue }
    }
}

struct HostTabIdentity: Hashable {
    let host: SavedHost
    let socket: Data
    let executable: Data
    let username: Data

    init(_ host: SavedHost) {
        self.host = host
        socket = Data(host.socket.utf8)
        executable = Data(host.executable.utf8)
        username = Data(host.username.utf8)
    }
}

struct OpenHostTabs {
    private(set) var ids: [String] = []

    mutating func open(_ id: String) {
        if !ids.contains(id) { ids.append(id) }
    }

    mutating func close(_ id: String) -> String? {
        guard let index = ids.firstIndex(of: id) else { return nil }
        ids.remove(at: index)
        return ids.isEmpty ? nil : ids[min(index, ids.count - 1)]
    }

    mutating func retain(_ available: [String]) {
        let saved = Set(available)
        ids.removeAll { !saved.contains($0) }
    }
}
