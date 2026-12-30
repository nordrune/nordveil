// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import GlassCore
import Security

/// Keeps drafts in the Keychain of this device, readable only while it is unlocked. They never get
/// into a backup that another device could open, and only this app reads them.
struct DraftKeychain: DraftStore {
    struct Failure: Error {
        let status: OSStatus
    }

    private var item: [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "com.berserkresults.nordveil.drafts",
            kSecAttrAccount: "drafts",
        ]
    }

    func read() throws -> Data? {
        var query = item
        query[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        return result as? Data
    }

    func write(_ data: Data) throws {
        let content: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let status = SecItemUpdate(item as CFDictionary, content as CFDictionary)
        guard status == errSecItemNotFound else { return try check(status) }
        try check(SecItemAdd(item.merging(content) { $1 } as CFDictionary, nil))
    }

    func remove() throws {
        let status = SecItemDelete(item as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw Failure(status: status) }
    }
}
