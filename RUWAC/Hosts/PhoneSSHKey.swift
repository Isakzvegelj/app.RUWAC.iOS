import CryptoKit
import Foundation
import NIOSSH
import Security

@MainActor
enum PhoneSSHKey {
    static func load() throws -> NIOSSHPrivateKey {
        try load(account: "device-ed25519")
    }

    static func load(account: String) throws -> NIOSSHPrivateKey {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.pzb.ruwac.ios.ssh",
            kSecAttrAccount as String: account,
        ]
        if let data = try read(query) {
            return try NIOSSHPrivateKey(ed25519Key: .init(rawRepresentation: data))
        }

        let key = Curve25519.Signing.PrivateKey()
        var item = query
        item[kSecValueData as String] = key.rawRepresentation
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
