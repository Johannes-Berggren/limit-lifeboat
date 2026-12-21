import Foundation
import Security

protocol VaultStorage {
    func read() throws -> (data: Data, revision: Data)?
    func commit(_ data: Data, replacing revision: Data?) throws
}

/// One compact record keeps the replay counters and credentials in the same
/// transaction. The item contains no user-supplied labels in its attributes.
struct SharingKeychain: VaultStorage {
    let namespace: String
    let group: String?
    let synthetic: Bool

    private func query() throws -> [String: Any] {
        var values: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: namespace + (synthetic ? ".pairing.fixtures.v1" : ".pairing.private.v1"),
            kSecAttrAccount as String: "vault",
            kSecAttrSynchronizable as String: false
        ]
        if let group {
            values[kSecUseDataProtectionKeychain as String] = true
            values[kSecAttrAccessGroup as String] = group
        } else if !synthetic {
            // A provisioning error must never downgrade a real vault.
            throw SharingError.locked
        }
        return values
    }

    func read() throws -> (data: Data, revision: Data)? {
        var request = try query()
        request[kSecReturnAttributes as String] = true
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var raw: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &raw)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let result = raw as? [String: Any],
              let data = result[kSecValueData as String] as? Data,
              let revision = result[kSecAttrGeneric as String] as? Data else { throw SharingError.locked }
        if group != nil {
            guard result[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String
            else { throw SharingError.locked }
        }
        return (data, revision)
    }

    func commit(_ data: Data, replacing revision: Data?) throws {
        guard data.count <= 3900 else { throw SharingError.full }
        var request = try query()
        let values: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrGeneric as String: Data(UUID().uuidString.utf8)
        ]
        let status: OSStatus
        if let revision {
            request[kSecAttrGeneric as String] = revision
            status = SecItemUpdate(request as CFDictionary, values as CFDictionary)
        } else {
            request.merge(values) { _, new in new }
            if group != nil {
                request[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            }
            status = SecItemAdd(request as CFDictionary, nil)
        }
        if status == errSecItemNotFound || status == errSecDuplicateItem { throw SharingError.changed }
        guard status == errSecSuccess else { throw SharingError.locked }
    }

    // Used only by the isolated two-machine test. Never clear an app vault.
    func removeTestItem() throws {
        guard synthetic, namespace.hasPrefix("com.limitlifeboat.test.") else { throw SharingError.invalid }
        let status = SecItemDelete(try query() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SharingError.locked }
    }
}
