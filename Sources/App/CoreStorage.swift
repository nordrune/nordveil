// SPDX-License-Identifier: AGPL-3.0-only
import CoreBridge
import Foundation
import GlassCore
import OSLog
import Security

/// Where the core keeps its files. Readable after the first unlock, and never in a backup, because
/// the passphrase does not leave this device either.
struct CoreStorage {
    enum Failure: LocalizedError {
        case missingAppGroup
        case strayDatabase

        var errorDescription: String? {
            switch self {
            case .missingAppGroup:
                "This build cannot open its App Group, so it was not signed correctly. "
                    + "Nothing was changed."
            case .strayDatabase:
                "There is a chat database outside the App Group. Nothing was changed, because "
                    + "starting a second one would split your chats."
            }
        }
    }

    private static let folder = "Nordveil"
    /// The core adds these to the prefix.
    private static let databaseSuffixes = ["_chat.db", "_agent.db"]

    /// The database has to open while the phone is locked, for a background round.
    static let protection: [FileAttributeKey: any Sendable] = [
        .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication
    ]
    /// For anything that is not encrypted, and for the copy of a backup.
    static let strictProtection: [FileAttributeKey: any Sendable] = [
        .protectionKey: FileProtectionType.complete
    ]

    let root: URL
    /// Nil only for Simulator builds without entitlements. Fully unsigned ones have no Keychain.
    let keychainGroup: String?

    static func prepare() throws -> CoreStorage {
        var (root, keychainGroup) = try locate()
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true, attributes: protection)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        return CoreStorage(root: root, keychainGroup: keychainGroup)
    }

    private static func locate() throws -> (root: URL, keychainGroup: String?) {
        let group = Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String
        let container = group.flatMap {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0)
        }
        #if targetEnvironment(simulator)
            let isSimulator = true
        #else
            let isSimulator = false
        #endif
        let sandbox = URL.applicationSupportDirectory.appending(path: folder)
        let location = StoreLocation(
            hasAppGroup: container != nil, isSimulator: isSimulator,
            sandboxHasDatabase: hasDatabase(in: sandbox))
        switch location {
        case .appGroup:
            guard let container else { throw Failure.missingAppGroup }
            return (container.appending(path: folder), group)
        case .sandbox:
            Logger(subsystem: "com.berserkresults.nordveil", category: "storage")
                .warning("No App Group in this Simulator build, so the app sandbox is used")
            return (sandbox, nil)
        case .missingAppGroup: throw Failure.missingAppGroup
        case .strayDatabase: throw Failure.strayDatabase
        }
    }

    private static func hasDatabase(in root: URL) -> Bool {
        databaseSuffixes.contains {
            FileManager.default.fileExists(atPath: prefix(in: root) + $0)
        }
    }

    static func prefix(in root: URL) -> String {
        root.appending(path: "chat").path(percentEncoded: false)
    }

    var databasePrefix: String { Self.prefix(in: root) }

    var databaseExists: Bool { Self.hasDatabase(in: root) }

    var paths: CorePaths { Self.paths(in: root) }

    static func paths(in root: URL) -> CorePaths {
        func path(_ name: String) -> String {
            root.appending(path: name).path(percentEncoded: false)
        }
        return CorePaths(files: path("files"), temporary: path("temp"), assets: path("assets"))
    }

    /// Where a backup is checked before it may take the place of this store.
    var staging: StagedStore { StagedStore(beside: root) }

    /// Set while another iPhone may have taken over this store.
    var moveMark: MoveMark { MoveMark(in: root) }

    /// Deletes the databases, every attachment, and the passphrase. The next `prepare` starts empty,
    /// and the next database gets a passphrase of its own.
    func erase() throws {
        try RetiredStore(of: root).retire()
        try finishErasing()
    }

    /// Does nothing unless an earlier `erase` was cut short.
    func finishErasing() throws {
        try RetiredStore(of: root).finish {
            // A new database can be there already, and it keeps the passphrase it was made with.
            if !databaseExists { try DatabaseKeychain.removeKey(for: self) }
            try staging.remove()
        }
    }

    /// The encrypted attachments of all profiles.
    var files: FileFolder { FileFolder(root: root.appending(path: "files")) }

    /// Nil for anything but a plain name, so a record can never point outside the folder.
    func file(named name: String) -> URL? {
        guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else { return nil }
        return root.appending(path: "files").appending(path: name)
    }

    /// An empty file under `name` or the next free one, so two attachments never share a name.
    func reserveFile(named name: String) throws -> URL {
        let folder = root.appending(path: "files")
        let free = FileName.unique(FileName.safe(name)) {
            FileManager.default.fileExists(
                atPath: folder.appending(path: $0).path(percentEncoded: false))
        }
        let file = folder.appending(path: free)
        guard
            FileManager.default.createFile(
                atPath: file.path(percentEncoded: false), contents: nil, attributes: Self.protection
            )
        else { throw CocoaError(.fileWriteUnknown) }
        return file
    }

    /// Files inherit the folder's protection. This also covers ones made before it was set.
    func protect() throws {
        let names = try FileManager.default.contentsOfDirectory(
            atPath: root.path(percentEncoded: false))
        for name in names {
            try FileManager.default.setAttributes(Self.protection, ofItemAtPath: path(name))
        }
    }

    static func protect(everythingIn folder: URL) throws {
        let files = FileManager.default
        let names = files.enumerator(atPath: folder.path(percentEncoded: false))
        while let name = names?.nextObject() as? String {
            try files.setAttributes(
                protection,
                ofItemAtPath: folder.appending(path: name).path(percentEncoded: false))
        }
    }

    /// The camera and the system's pickers leave files here too. Our own folders have owners that
    /// empty them, except at launch.
    static func removeTemporaryFiles(keepsOwn: Bool = false) {
        let files = FileManager.default
        let own = Set(
            [exportFolder, archiveFolder, TemporaryExports.captureFolder].map(\.lastPathComponent))
        let found =
            (try? files.contentsOfDirectory(
                at: .temporaryDirectory, includingPropertiesForKeys: nil)) ?? []
        for file in found where !keepsOwn || !own.contains(file.lastPathComponent) {
            try? files.removeItem(at: file)
        }
    }

    /// Decrypted copies for the share sheet, readable only while the device is unlocked.
    static let exportFolder = URL.temporaryDirectory.appending(path: "export")

    /// One backup at a time, outside the App Group.
    static let archiveFolder = URL.temporaryDirectory.appending(path: "backup")

    /// The core fails an export when its folder for wallpapers is missing, and this app has none.
    func createArchiveFolders() throws {
        for folder in ["files", "assets/wallpapers"] {
            try FileManager.default.createDirectory(
                at: root.appending(path: folder), withIntermediateDirectories: true,
                attributes: Self.protection)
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

    /// iOS accepts an App Group ID as an access group, without a team prefix or another entitlement.
    private static func item(in group: String?) -> [CFString: Any] {
        var item: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "com.berserkresults.nordveil.database",
            kSecAttrAccount: "passphrase",
        ]
        if let group { item[kSecAttrAccessGroup] = group }
        return item
    }

    static func key(for storage: CoreStorage) throws -> DatabaseKey {
        let item = item(in: storage.keychainGroup)
        let stored = try read(item)
        let policy = DatabaseKeyPolicy(
            hasStoredKey: stored != nil, databaseExists: storage.databaseExists)
        switch policy {
        case .useStored: return DatabaseKey(stored ?? "")
        case .lost: throw Failure.lostKey
        case .create:
            let created = try random()
            try add(created, as: item)
            return DatabaseKey(created)
        }
    }

    /// Only for a store that is gone.
    static func removeKey(for storage: CoreStorage) throws {
        let status = SecItemDelete(item(in: storage.keychainGroup) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw Failure.keychain(status)
        }
    }

    /// Nil only when there is no item. Any other status is an error, never a reason for a new key.
    private static func read(_ item: [CFString: Any]) throws -> String? {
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

    private static func add(_ passphrase: String, as item: [CFString: Any]) throws {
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
