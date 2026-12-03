import CryptoKit
import Foundation
import NIOSSH
import Security
import XCTest
@testable import RUWAC

final class PhoneSSHKeyTests: XCTestCase {
    private func query(for account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.pzb.ruwac.ios.ssh",
            kSecAttrAccount as String: account
        ]
    }

    @MainActor
    func testReloadKeepsTheEnrolledDeviceOnlyPublicKey() throws {
        let account = "test-" + UUID().uuidString
        let query = query(for: account)
        defer { SecItemDelete(query as CFDictionary) }

        let first = try PhoneSSHKey.load(account: account)
        let next = try PhoneSSHKey.load(account: account)
        let enrollment = String(openSSHPublicKey: first.publicKey)
        XCTAssertTrue(enrollment.hasPrefix("ssh-ed25519 "))
        XCTAssertEqual(String(openSSHPublicKey: next.publicKey), enrollment)

        var attributes = query
        attributes[kSecReturnAttributes as String] = true
        var item: CFTypeRef?
        XCTAssertEqual(SecItemCopyMatching(attributes as CFDictionary, &item), errSecSuccess)
        let values = try XCTUnwrap(item as? [String: Any])
        XCTAssertEqual(values[kSecAttrAccessible as String] as? String, kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
    }

    @MainActor
    func testRenamingAnExistingKeyKeepsItsKeychainBytesAndRejectsInvalidComments() throws {
        let account = "test-" + UUID().uuidString
        let query = query(for: account)
        let existing = Curve25519.Signing.PrivateKey()
        var item = query
        item[kSecValueData as String] = existing.rawRepresentation
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        XCTAssertEqual(SecItemAdd(item as CFDictionary, nil), errSecSuccess)
        defer { SecItemDelete(query as CFDictionary) }

        let before = String(openSSHPublicKey: try PhoneSSHKey.load(account: account).publicKey)
        XCTAssertEqual(try PhoneSSHKey.comment(account: account), "RUWAC")
        XCTAssertThrowsError(try PhoneSSHKey.rename("Unsafe\nkey", account: account))
        XCTAssertEqual(try PhoneSSHKey.comment(account: account), "RUWAC")
        XCTAssertEqual(try PhoneSSHKey.rename(" Lab Phone ", account: account), "Lab Phone")
        XCTAssertEqual(try PhoneSSHKey.comment(account: account), "Lab Phone")
        XCTAssertEqual(String(openSSHPublicKey: try PhoneSSHKey.load(account: account).publicKey), before)

        var read = query
        read[kSecReturnData as String] = true
        var value: CFTypeRef?
        XCTAssertEqual(SecItemCopyMatching(read as CFDictionary, &value), errSecSuccess)
        XCTAssertEqual(value as? Data, existing.rawRepresentation)
    }

    @MainActor
    func testUnreadableKeyBytesArePreservedForRecovery() throws {
        let account = "test-" + UUID().uuidString
        let query = query(for: account)
        let malformed = Data([0])
        var item = query
        item[kSecValueData as String] = malformed
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        XCTAssertEqual(SecItemAdd(item as CFDictionary, nil), errSecSuccess)
        defer { SecItemDelete(query as CFDictionary) }

        XCTAssertThrowsError(try PhoneSSHKey.load(account: account))
        var read = query
        read[kSecReturnData as String] = true
        var value: CFTypeRef?
        XCTAssertEqual(SecItemCopyMatching(read as CFDictionary, &value), errSecSuccess)
        XCTAssertEqual(value as? Data, malformed)
    }
}
