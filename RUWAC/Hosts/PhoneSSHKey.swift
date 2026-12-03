import CryptoKit
import Foundation
import NIOSSH
import Security

@MainActor
enum PhoneSSHKey {
    private static let deviceAccount = "device-ed25519"

    private static func query(for account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.pzb.ruwac.ios.ssh",
            kSecAttrAccount as String: account,
        ]
    }

    static func load(account: String = deviceAccount) throws -> NIOSSHPrivateKey {
        let query = query(for: account)
        if let data = try read(query) {
            return try NIOSSHPrivateKey(ed25519Key: .init(rawRepresentation: data))
        }

        let key = Curve25519.Signing.PrivateKey()
        var item = query
        item[kSecValueData as String] = key.rawRepresentation
        item[kSecAttrGeneric as String] = Data("RUWAC-\(UUID().uuidString.prefix(6))".utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        switch SecItemAdd(item as CFDictionary, nil) {
        case errSecSuccess:
            return NIOSSHPrivateKey(ed25519Key: key)
        case errSecDuplicateItem:
            if let data = try read(query) {
                return try NIOSSHPrivateKey(ed25519Key: .init(rawRepresentation: data))
            }
            fallthrough
        default:
            throw HostCatalogError.message("Couldn’t save this device’s SSH key in Keychain.")
        }
    }

    static func comment(account: String = deviceAccount) throws -> String {
        var query = query(for: account)
        query[kSecReturnAttributes as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let attributes = item as? [String: Any] else {
            throw HostCatalogError.message("Couldn’t open this device’s SSH key name in Keychain.")
        }
        guard let value = attributes[kSecAttrGeneric as String] as? Data,
              let name = String(data: value, encoding: .utf8) else { return "RUWAC" }
        return PhoneKeyComment.normalized(name) ?? "RUWAC"
    }

    static func rename(_ name: String, account: String = deviceAccount) throws -> String {
        guard let comment = PhoneKeyComment.normalized(name) else {
            throw HostCatalogError.message("Use 1–64 letters, numbers, spaces or . _ @ + -. Start with a letter or number.")
        }
        let attributes = [kSecAttrGeneric as String: Data(comment.utf8)]
        guard SecItemUpdate(query(for: account) as CFDictionary, attributes as CFDictionary) == errSecSuccess else {
            throw HostCatalogError.message("Couldn’t save this device’s SSH key name in Keychain.")
        }
        return comment
    }

    private static func read(_ query: [String: Any]) throws -> Data? {
        var query = query
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        switch SecItemCopyMatching(query as CFDictionary, &item) {
        case errSecItemNotFound: return nil
        case errSecSuccess:
            if let data = item as? Data { return data }
            fallthrough
        default:
            throw HostCatalogError.message("Couldn’t open this device’s SSH key in Keychain.")
        }
    }
}
