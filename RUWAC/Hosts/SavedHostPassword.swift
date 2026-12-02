import Foundation
import Security

extension Notification.Name {
    static let savedHostPasswordChanged = Notification.Name("ruwac.savedHostPasswordChanged")
}

@MainActor
enum SavedHostPassword {
    struct Scope: Codable, Equatable {
        let address: Data
        let username: Data
        let port: Int
        let fingerprint: String
        let executable: Data
        let socket: Data

        init(_ host: SavedHost) {
            address = Data(host.hostname.utf8)
            username = Data(host.username.utf8)
            port = host.port
            fingerprint = host.fingerprint
            executable = Data(host.executable.utf8)
            socket = Data(host.socket.utf8)
        }
    }

    private struct Entry: Codable {
        let scope: Scope
        let password: String
    }

    static func canStore(_ host: SavedHost) -> Bool {
        host.auth == .password && !host.username.isEmpty && !host.fingerprint.isEmpty
    }

    static func isSaved(for host: SavedHost) -> Bool {
        (try? password(for: host)) != nil
    }

    static func connection(for host: SavedHost) -> SavedSSHTransport? {
        guard let password = try? Self.password(for: host) else { return nil }
        return SavedSSHTransport(host: host, credential: .password(password)) { result in
            guard case .failure(.authentication) = result else { return }
            Task { @MainActor in
                guard (try? self.password(for: host)) == password else { return }
                try? forget(host)
            }
        }
    }

    static func connection(for host: SavedHost, password: String, remember: Bool) -> SavedSSHTransport {
        SavedSSHTransport(host: host, credential: .password(password)) { result in
            guard case .success = result else { return }
            Task { @MainActor in
                do {
                    if remember { try save(password, for: host) }
                    else { try forget(host) }
                } catch {
                    NotificationCenter.default.post(name: .savedHostPasswordChanged, object: host.id,
                                                    userInfo: ["error": error.localizedDescription])
                }
            }
        }
    }

    static func password(for host: SavedHost) throws -> String? {
        guard canStore(host) else { return nil }
        var query = item(for: host)
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        switch SecItemCopyMatching(query as CFDictionary, &item) {
        case errSecItemNotFound: return nil
        case errSecSuccess:
            if let data = item as? Data {
                let entry = try JSONDecoder().decode(Entry.self, from: data)
                return entry.scope == Scope(host) ? entry.password : nil
            }
            fallthrough
        default:
            throw HostCatalogError.message("Couldn’t open this host’s password in Keychain.")
        }
    }

    static func save(_ password: String, for host: SavedHost) throws {
        guard canStore(host), !password.isEmpty else {
            throw HostCatalogError.message("Verify the host and enter its SSH password before saving it.")
        }
        let query = item(for: host)
        let bytes = try JSONEncoder().encode(Entry(scope: Scope(host), password: password))
        let attributes: [String: Any] = [kSecValueData as String: bytes]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = query
            attributes[kSecValueData as String] = bytes
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(attributes as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw HostCatalogError.message("Couldn’t save this host’s password in Keychain.")
        }
        NotificationCenter.default.post(name: .savedHostPasswordChanged, object: host.id)
    }

    static func forget(_ host: SavedHost) throws {
        let status = SecItemDelete(item(for: host) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw HostCatalogError.message("Couldn’t remove this host’s password from Keychain.")
        }
        if status == errSecSuccess {
            NotificationCenter.default.post(name: .savedHostPasswordChanged, object: host.id)
        }
    }

    private static func item(for host: SavedHost) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.pzb.ruwac.ios.ssh-password",
            kSecAttrAccount as String: host.id,
            kSecAttrSynchronizable as String: false,
        ]
    }
}
