// SPDX-License-Identifier: AGPL-3.0-only
import CoreBridge
import Foundation
import GlassCore
import Network
import OSLog

/// Owns the one open core session: its store, its event pump, and its network status.
actor CoreHost: CoreLink {
    nonisolated let events: AsyncStream<CoreEvent>
    nonisolated let suspension = SuspensionLatch()
    private let output: AsyncStream<CoreEvent>.Continuation
    private let session: CoreSession
    private var opening: Task<CorePaths, any Error>?
    /// Network status the core has not accepted yet, because the store was closed.
    private var unsentNetwork: NetworkInfo?
    private let exports = TemporaryExports(
        root: CoreStorage.exportFolder, protection: CoreStorage.strictProtection)
    private let captures = TemporaryExports(
        root: TemporaryExports.captureFolder, protection: CoreStorage.strictProtection)

    init(session: CoreSession) {
        self.session = session
        (events, output) = AsyncStream.makeStream()
        // What was still being shared or recorded when the app ended.
        CoreStorage.removeTemporaryFiles()
    }

    func open() async throws -> CorePaths {
        let paths = try await openOnce()
        try await session.ensureStoreIsOpen()
        await sendNetwork()
        return paths
    }

    func closeStore() async throws {
        do {
            try await session.closeStore()
        } catch {
            Logger(subsystem: "com.berserkresults.nordveil", category: "storage")
                .error("The database did not close for the background")
            throw error
        }
    }

    func reopenStore() async throws {
        try await session.reopenStore()
        await sendNetwork()
    }

    /// Callers that arrive meanwhile share the attempt, and a failed attempt can be repeated.
    private func openOnce() async throws -> CorePaths {
        if let opening { return try await opening.value }
        let attempt = Task { try await openStore() }
        opening = attempt
        do {
            return try await attempt.value
        } catch {
            opening = nil
            throw error
        }
    }

    func exchange(_ command: String) async throws -> Data {
        try await session.send(command).json
    }

    func prepareArchive() throws -> URL {
        removeArchive()
        try CoreStorage.prepare().createArchiveFolders()
        let folder = CoreStorage.archiveFolder
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete])
        let day = Date.now.formatted(.iso8601.year().month().day())
        return folder.appending(path: "Nordveil \(day).zip")
    }

    func removeArchive() {
        try? FileManager.default.removeItem(at: CoreStorage.archiveFolder)
    }

    func databasePassphrase() throws -> String {
        try DatabaseKeychain.key(for: CoreStorage.prepare()).rawValue
    }

    // MARK: Files

    func storeFile(_ data: Data, name: String) async throws -> FileSource {
        try await store(as: name) { [session] in try await session.writeFile(data, to: $0) }
    }

    func storeFile(
        from url: URL, name: String, limit: Int64
    ) async throws -> (source: FileSource, size: Int64) {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        return try await Self.coordinate(url) { file in
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true, let size = values.fileSize else {
                throw ChatFailure.unreadableFile
            }
            guard size <= limit else { throw ChatFailure.fileTooLarge }
            let source = try await self.store(as: name) {
                [session = self.session] in
                try await session.encryptFile(from: file.path(percentEncoded: false), to: $0)
            }
            return (source, Int64(size))
        }
    }

    /// Runs `read` while the file is held still, after a cloud provider has put it on this device.
    /// The coordinator only knows blocking work, so its thread waits here and never one of the
    /// threads `read` needs.
    private static func coordinate<Value: Sendable>(
        _ url: URL, _ read: @escaping @Sendable (URL) async throws -> Value
    ) async throws -> Value {
        try await coordinateBlocking(url) { file in
            let result = OSAllocatedUnfairLock<Result<Value, any Error>?>(initialState: nil)
            let done = DispatchSemaphore(value: 0)
            Task.detached(priority: .userInitiated) {
                let outcome: Result<Value, any Error>
                do { outcome = .success(try await read(file)) } catch { outcome = .failure(error) }
                result.withLock { $0 = outcome }
                done.signal()
            }
            done.wait()
            guard let outcome = result.withLock({ $0 }) else { throw CancellationError() }
            return try outcome.get()
        }
    }

    private static func coordinateBlocking<Value: Sendable>(
        _ url: URL, _ read: @escaping @Sendable (URL) throws -> Value
    ) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var result: Result<Value, any Error>?
                var problem: NSError?
                NSFileCoordinator().coordinate(readingItemAt: url, error: &problem) { file in
                    result = Result { try read(file) }
                }
                continuation.resume(
                    with: result ?? .failure(problem ?? CocoaError(.fileReadUnknown)))
            }
        }
    }

    private func store(
        as name: String, _ encrypt: (String) async throws -> FileKey
    ) async throws -> FileSource {
        let file = try CoreStorage.prepare().reserveFile(named: name)
        do {
            let key = try await encrypt(file.path(percentEncoded: false))
            return FileSource(name: file.lastPathComponent, key: key.key, nonce: key.nonce)
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    func removeFile(_ source: FileSource) {
        guard let file = try? CoreStorage.prepare().file(named: source.filePath) else { return }
        try? FileManager.default.removeItem(at: file)
    }

    func hasFiles(_ sources: [FileSource]) throws -> Bool {
        let storage = try CoreStorage.prepare()
        return sources.allSatisfy { storage.file(named: $0.filePath).map(Self.exists) ?? false }
    }

    func fileUsage() throws -> FileUsage { try CoreStorage.prepare().files.usage() }
    func removeAllFiles() throws { try CoreStorage.prepare().files.removeAll() }

    private static func exists(_ file: URL) -> Bool {
        FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
    }

    func readFile(_ source: FileSource) async throws -> Data {
        let path = try path(of: source)
        guard let key = FileKey(source) else { return try await Self.readPlain(path) }
        return try await session.readFile(at: path, key: key)
    }

    /// Only for files that came with a backup of another app.
    @concurrent
    private static func readPlain(_ path: String) async throws -> Data {
        try Data(contentsOf: URL(filePath: path))
    }

    func exportFile(_ source: FileSource, name: String) async throws -> URL {
        let path = try path(of: source)
        return try await exports.make(name: name) { [session] copy in
            guard let key = FileKey(source) else {
                return try await Self.readPlain(path).write(to: copy)
            }
            try await session.decryptFile(
                at: path, key: key, to: copy.path(percentEncoded: false))
        }
    }

    func removeExport(_ file: URL) async { await exports.remove(file) }
    func removeExports() async {
        await exports.removeAll()
        await captures.removeAll()
        CoreStorage.removeTemporaryFiles(keepsOwn: true)
    }

    func reserveCapture(name: String) async throws -> URL { try await captures.reserve(name: name) }
    func removeCapture(_ file: URL) async { await captures.remove(file) }

    func resizeImage(_ data: Data, limit: Int32) async throws -> Data {
        try await session.resizeImage(data, limit: limit)
    }

    func imageURI(_ data: Data, limit: Int32) async throws -> String {
        try await session.imageURI(data, limit: limit)
    }

    private func path(of source: FileSource) throws -> String {
        guard let file = try CoreStorage.prepare().file(named: source.filePath) else {
            throw ChatFailure.unreadableFile
        }
        guard Self.exists(file) else { throw ChatFailure.fileRemoved }
        return file.path(percentEncoded: false)
    }

    private func openStore() async throws -> CorePaths {
        let storage = try CoreStorage.prepare()
        let key = try DatabaseKeychain.key(for: storage)
        try await session.open(
            CoreStore(path: storage.databasePrefix, key: key, confirmation: .yesUp),
            setUp: { try storage.protect() })
        Task { await pumpEvents() }
        Task { await reportNetwork() }
        return storage.paths
    }

    /// The only reader of core events. The core blocks up to 15 seconds per call, off this actor.
    private func pumpEvents() async {
        while true {
            do {
                guard let reply = try await session.nextEvent() else { continue }
                let update = CoreEvent(json: reply.json)
                if update.event == .suspended { await suspension.didSuspend() }
                if update.event != .other { output.yield(update) }
            } catch {
                return
            }
        }
    }

    /// Tells the core about network changes, so it reconnects at once instead of backing off.
    private func reportNetwork() async {
        var last: NetworkInfo?
        for await path in NWPathMonitor() {
            let info = NetworkInfo(kind: .init(path), isOnline: path.status == .satisfied)
            guard info != last else { continue }
            last = info
            unsentNetwork = info
            await sendNetwork()
        }
    }

    private func sendNetwork() async {
        guard let info = unsentNetwork,
            (try? await exchange(WireCommand.networkInfo(info).text)) != nil
        else { return }
        if unsentNetwork == info { unsentNetwork = nil }
    }
}

extension FileKey {
    fileprivate init?(_ source: FileSource) {
        guard let arguments = source.cryptoArgs else { return nil }
        self.init(key: arguments.fileKey, nonce: arguments.fileNonce)
    }
}

extension NetworkInfo.Kind {
    fileprivate init(_ path: NWPath) {
        self =
            if path.usesInterfaceType(.wiredEthernet) {
                .ethernet
            } else if path.usesInterfaceType(.wifi) {
                .wifi
            } else if path.usesInterfaceType(.cellular) {
                .cellular
            } else {
                path.status == .satisfied ? .other : .none
            }
    }
}
