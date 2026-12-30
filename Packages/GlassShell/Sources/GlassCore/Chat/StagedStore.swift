// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// The folder an import is put together in, beside the live store. The live folder always holds one
/// complete store. After the swap this one holds the old store, which goes only once the new one has
/// opened in its place.
public struct StagedStore: Sendable {
    private let root: URL
    private let live: URL

    public init(beside live: URL) {
        self.live = live
        root = live.deletingLastPathComponent()
            .appending(path: live.lastPathComponent + "-import")
    }

    public var archive: URL { root.appending(path: "backup.zip") }
    public var unpacked: URL { root.appending(path: "unpacked") }
    public var store: URL { root.appending(path: "store") }

    /// Starts empty. The store gets the protection it will need as the live one, and what is unpacked
    /// gets a stricter one.
    public func prepare(
        protection: [FileAttributeKey: Any]?, storeProtection: [FileAttributeKey: Any]?
    ) throws {
        try remove()
        let files = FileManager.default
        try files.createDirectory(
            at: unpacked, withIntermediateDirectories: true, attributes: protection)
        try files.createDirectory(
            at: store, withIntermediateDirectories: true, attributes: storeProtection)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        for var folder in [root, store] { try folder.setResourceValues(values) }
    }

    /// The core leaves a copy of each database it replaced.
    public func removeLeftovers() throws {
        let files = FileManager.default
        for name in try files.contentsOfDirectory(atPath: store.path(percentEncoded: false))
        where name.hasSuffix(".bak") || name.hasSuffix(".exported") {
            try files.removeItem(at: store.appending(path: name))
        }
    }

    /// Exchanges both folders in one step of the file system, so ending the app at any moment leaves
    /// a complete store in the live place. A second call undoes the first.
    public func swap() throws {
        #if canImport(Darwin)
            let staged = store.path(percentEncoded: false)
            guard renamex_np(staged, live.path(percentEncoded: false), UInt32(RENAME_SWAP)) == 0
            else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        #else
            // Only tests run here.
            let aside = root.appending(path: "aside")
            try FileManager.default.moveItem(at: live, to: aside)
            try FileManager.default.moveItem(at: store, to: live)
            try FileManager.default.moveItem(at: aside, to: store)
        #endif
    }

    /// What an import that was cut short unpacked. The staged store is encrypted, and it can be the old
    /// one, so it stays for `remove`.
    public func removeArchive() {
        for file in [archive, unpacked] { try? FileManager.default.removeItem(at: file) }
    }

    public func remove() throws {
        guard FileManager.default.fileExists(atPath: root.path(percentEncoded: false)) else {
            return
        }
        try FileManager.default.removeItem(at: root)
    }
}
