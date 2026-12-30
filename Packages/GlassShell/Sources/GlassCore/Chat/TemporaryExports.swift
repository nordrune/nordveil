// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// Files that are not encrypted yet or any more: decrypted copies for the share sheet and the file
/// viewer, and what the microphone and the camera record. Each has a folder of its own, and removing
/// all of them also catches the ones that are still being written.
public actor TemporaryExports {
    /// Recordings, and picked videos before they are encrypted.
    public static let captureFolder = URL.temporaryDirectory.appending(path: "capture")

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
        let file = try reserve(name: name)
        do {
            try await write(file)
            guard generation == self.generation else { throw CancellationError() }
            return file
        } catch {
            remove(file)
            throw generation == self.generation ? error : CancellationError()
        }
    }

    /// An empty protected file. Others beside it inherit the protection and go with it.
    public func reserve(name: String) throws -> URL {
        let folder = root.appending(path: UUID().uuidString)
        let file = folder.appending(path: FileName.safe(name))
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: protection)
        guard
            FileManager.default.createFile(
                atPath: file.path(percentEncoded: false), contents: nil, attributes: protection)
        else {
            remove(file)
            throw CocoaError(.fileWriteUnknown)
        }
        return file
    }

    public func remove(_ file: URL) {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    public func removeAll() {
        generation += 1
        try? FileManager.default.removeItem(at: root)
    }
}
