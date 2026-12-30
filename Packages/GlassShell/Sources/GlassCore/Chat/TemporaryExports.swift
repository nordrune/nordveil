// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// Decrypted copies for the share sheet and the file viewer. Each has a folder of its own, and
/// removing all of them also catches the ones that are still being written.
public actor TemporaryExports {
    private let root: URL
    /// Nil only in tests, where the system has no file protection.
    private let protection: [FileAttributeKey: any Sendable]?
    private var generation = 0

    public init(root: URL, protection: [FileAttributeKey: any Sendable]?) {
        self.root = root
        self.protection = protection
    }

    /// The file exists and is protected before `write` fills it.
    public func make(
        name: String, write: @Sendable (URL) async throws -> Void
    ) async throws -> URL {
        let generation = generation
        let folder = root.appending(path: UUID().uuidString)
        let file = folder.appending(path: FileName.safe(name))
        do {
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: protection)
            guard
                FileManager.default.createFile(
                    atPath: file.path(percentEncoded: false), contents: nil, attributes: protection)
            else { throw CocoaError(.fileWriteUnknown) }
            try await write(file)
            guard generation == self.generation else { throw CancellationError() }
            return file
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw generation == self.generation ? error : CancellationError()
        }
    }

    public func remove(_ file: URL) {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    public func removeAll() {
        generation += 1
        try? FileManager.default.removeItem(at: root)
    }
}
