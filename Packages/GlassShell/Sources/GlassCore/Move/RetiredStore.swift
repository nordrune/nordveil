// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// The live store on its way out. It leaves its place in one step of the file system, so ending the app
/// at any moment leaves either all of it or none, and never a database without its passphrase. What is
/// left in the folder beside it goes now or at the next launch.
public struct RetiredStore: Sendable {
    private let live: URL
    private let root: URL

    public init(of live: URL) {
        self.live = live
        root = live.deletingLastPathComponent()
            .appending(path: live.lastPathComponent + "-erased")
    }

    public var exists: Bool {
        FileManager.default.fileExists(atPath: root.path(percentEncoded: false))
    }

    public func retire() throws {
        if exists { try FileManager.default.removeItem(at: root) }
        try FileManager.default.moveItem(at: live, to: root)
    }

    /// `forgetKey` runs even when a file could not be deleted, because nothing opens it without the key.
    /// The folder goes last, so whatever failed is tried again.
    public func finish(forgetKey: () throws -> Void) throws {
        guard exists else { return }
        let files = FileManager.default
        var failure: (any Error)?
        do {
            for file in try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
                try files.removeItem(at: file)
            }
        } catch {
            failure = error
        }
        try forgetKey()
        if let failure { throw failure }
        try files.removeItem(at: root)
    }
}

/// A note beside the databases that says the new iPhone may have them by now. It leaves with them.
public struct MoveMark: Sendable {
    private let file: URL

    public init(in store: URL) { file = store.appending(path: "move-unconfirmed") }

    public var exists: Bool {
        FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
    }

    /// Returns when it is on the disk.
    public func set(protection: [FileAttributeKey: any Sendable]?) throws {
        guard
            FileManager.default.createFile(
                atPath: file.path(percentEncoded: false), contents: nil, attributes: protection)
        else { throw CocoaError(.fileWriteUnknown) }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.write(contentsOf: Data([1]))
        try handle.synchronize()
    }

    public func remove() throws {
        if exists { try FileManager.default.removeItem(at: file) }
    }
}
