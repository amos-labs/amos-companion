import XCTest
import Security

final class CredentialStorageTests: XCTestCase {
    func testSignedHostCanStoreDeviceOnlyCredential() throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.amoslabs.meetingcompanion.unit-test",
            kSecAttrAccount as String: UUID().uuidString, kSecAttrSynchronizable as String: false]
        defer { SecItemDelete(query as CFDictionary) }
        let secret = Data("disposable-test-value".utf8)
        let attributes = query.merging([kSecValueData as String: secret,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { _, new in new }
        let status = SecItemAdd(attributes as CFDictionary, nil)
        XCTAssertEqual(status, errSecSuccess, "Keychain write status: \(status)")
        guard status == errSecSuccess else { return }
        var read = query; read[kSecReturnData as String] = true
        var result: CFTypeRef?
        XCTAssertEqual(SecItemCopyMatching(read as CFDictionary, &result), errSecSuccess)
        XCTAssertEqual(result as? Data, secret)
    }
}
