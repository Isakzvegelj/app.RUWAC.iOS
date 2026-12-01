import CoreFoundation
import Foundation

enum HostImport {
    static let maximumBytes = 2 * 1024 * 1024
    private static let hostKeys: Set<String> = [
        "id", "name", "hostname", "port", "username", "group", "fingerprint", "executable", "socket", "auth",
    ]

    static func read(from url: URL) throws -> [SavedHost] {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        var coordinationError: NSError?
        var result: Result<Data, any Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { file in
            result = Result { try readBoundedFile(file, limit: maximumBytes) }
        }
        guard coordinationError == nil, let result else {
            throw HostCatalogError.message("Unable to open host JSON.")
        }
        let data: Data
        do {
            data = try result.get()
        } catch {
            throw HostCatalogError.message("Unable to read host JSON.")
        }
        return try parse(data)
    }

    static func parse(_ data: Data) throws -> [SavedHost] {
        guard data.count <= maximumBytes else {
            throw HostCatalogError.message("Host JSON must be at most 2 MiB.")
        }
        guard String(data: data, encoding: .utf8) != nil,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw HostCatalogError.message("Choose a valid UTF-8 host JSON file.")
        }
        guard Set(root.keys).isSubset(of: ["schema", "hosts"]) else {
            throw HostCatalogError.message("Unexpected field in host JSON.")
        }
        guard root["schema"] as? String == "ruwac.hosts.v1" else {
            throw HostCatalogError.message("Expected ruwac.hosts.v1 JSON.")
        }
        guard let rows = root["hosts"] as? [Any], (1...1000).contains(rows.count) else {
            throw HostCatalogError.message("Import between 1 and 1000 hosts.")
        }

        var ids: Set<String> = []
        var endpoints: Set<SavedHost.Endpoint> = []
        var hosts: [SavedHost] = []
        for (index, row) in rows.enumerated() {
            let host: SavedHost
            do {
                host = try parseHost(row)
            } catch {
                throw HostCatalogError.message("Host \(index + 1): \(error.localizedDescription)")
            }
            guard ids.insert(host.id).inserted else {
                throw HostCatalogError.message("Duplicate host IDs in file.")
            }
            guard endpoints.insert(host.endpoint).inserted else {
                throw HostCatalogError.message("Duplicate SSH endpoints in file.")
            }
            hosts.append(host)
        }
        return hosts
    }

    private static func parseHost(_ value: Any) throws -> SavedHost {
        guard let row = value as? [String: Any] else {
            throw HostCatalogError.message("Expected a host object.")
        }
        guard Set(row.keys).isSubset(of: hostKeys) else {
            throw HostCatalogError.message("Unexpected or secret field.")
        }
        func text(_ key: String, default fallback: String = "") throws -> String {
            guard let value = row[key] else { return fallback }
            guard let string = value as? String else { throw HostCatalogError.message("\(key) must be text.") }
            return string
        }

        var port = SavedHost.defaultPort
        if let value = row["port"] {
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  !["f", "d"].contains(String(cString: number.objCType)) else {
                throw HostCatalogError.message("port must be an integer.")
            }
            guard (1...65535).contains(number.int64Value) else {
                throw HostCatalogError.message("Invalid SSH port.")
            }
            port = number.intValue
        }

        let suppliedID = try text("id")
        let id = suppliedID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? UUID().uuidString : suppliedID
        let group = try text("group")
        guard id.utf16.count <= 100, !id.containsISOControl else {
            throw HostCatalogError.message("Invalid host ID.")
        }
        guard group.utf16.count <= 200, !group.containsISOControl else {
            throw HostCatalogError.message("Invalid group.")
        }
        guard let auth = HostAuthentication(rawValue: try text("auth", default: HostAuthentication.password.rawValue)) else {
            throw HostCatalogError.message("Use PASSWORD or PHONE_KEY for auth.")
        }

        let host = try SavedHost(
            id: id,
            name: text("name"), hostname: text("hostname"), port: port, username: text("username"),
            group: group, fingerprint: text("fingerprint"), executable: text("executable", default: SavedHost.defaultExecutable),
            socket: text("socket"), auth: auth
        )
        try host.validate()
        return host
    }
}

/// Read one byte beyond the limit so even a growing file cannot be read unbounded.
func readBoundedFile(_ url: URL, limit: Int) throws -> Data {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    var data = Data()
    while data.count <= limit,
          let chunk = try file.read(upToCount: min(64 * 1024, limit + 1 - data.count)),
          !chunk.isEmpty {
        data.append(chunk)
    }
    return data
}
