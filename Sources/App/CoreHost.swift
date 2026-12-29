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

    init(session: CoreSession) {
        self.session = session
        (events, output) = AsyncStream.makeStream()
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

    private func openStore() async throws -> CorePaths {
        // A backup that was still being shared when the app ended.
        removeArchive()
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
