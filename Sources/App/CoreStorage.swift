// SPDX-License-Identifier: AGPL-3.0-only
import CoreBridge
import Foundation
import GlassCore
import Security

/// Where the core keeps its files. Readable after the first unlock, and never in a backup, because
/// the passphrase does not leave this device either.
struct CoreStorage {
    private static var protection: [FileAttributeKey: Any] {
        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
    }

    let root: URL

    static func prepare() throws -> CoreStorage {
        var root = URL.applicationSupportDirectory.appending(path: "Nordveil")
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true, attributes: protection)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        return CoreStorage(root: root)
    }

    /// The core adds `_chat.db` and `_agent.db`.
    var databasePrefix: String { root.appending(path: "chat").path(percentEncoded: false) }

    var databaseExists: Bool {
        ["_chat.db", "_agent.db"].contains {
            FileManager.default.fileExists(atPath: databasePrefix + $0)
        }
    }

    var paths: CorePaths {
        CorePaths(files: path("files"), temporary: path("temp"), assets: path("assets"))
    }

    /// Files inherit the folder's protection. This also covers ones made before it was set.
    func protect() throws {
        let names = try FileManager.default.contentsOfDirectory(
            atPath: root.path(percentEncoded: false))
        for name in names {
            try FileManager.default.setAttributes(Self.protection, ofItemAtPath: path(name))
        }
    }

    private func path(_ name: String) -> String {
        root.appending(path: name).path(percentEncoded: false)
    }
}

/// Keeps the database passphrase in the Keychain of this device.
enum DatabaseKeychain {
    enum Failure: LocalizedError {
        case keychain(OSStatus)
        case random(OSStatus)
        case lostKey

        var errorDescription: String? {
            switch self {
            case .keychain(let status): "The Keychain is not available (\(status))."
            case .random(let status): "The system could not make a passphrase (\(status))."
            case .lostKey:
                "The passphrase of your chat database is missing from the Keychain, so the "
                    + "database cannot be opened. Nothing was changed."
            }
        }
    }

    private static var item: [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "com.berserkresults.nordveil.database",
            kSecAttrAccount: "passphrase",
        ]
    }

    static func key(databaseExists: Bool) throws -> DatabaseKey {
        let stored = try read()
        switch DatabaseKeyPolicy(hasStoredKey: stored != nil, databaseExists: databaseExists) {
        case .useStored: return DatabaseKey(stored ?? "")
        case .lost: throw Failure.lostKey
        case .create:
            let created = try random()
            try add(created)
            return DatabaseKey(created)
        }
    }

    /// Nil only when there is no item. Any other status is an error, never a reason for a new key.
    private static func read() throws -> String? {
        var query = item
        query[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data, !data.isEmpty else {
            throw Failure.keychain(status)
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func add(_ passphrase: String) throws {
        var attributes = item
        attributes[kSecValueData] = Data(passphrase.utf8)
        attributes[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure.keychain(status) }
    }

    private static func random() throws -> String {
        var bytes = [UInt8](repeating: 0, count: DatabaseKeyPolicy.byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else { throw Failure.random(status) }
        return DatabaseKeyPolicy.passphrase(from: bytes)
    }
}
