// SPDX-License-Identifier: AGPL-3.0-only
import CoreBridge
import Foundation
import GlassCore
import Network

/// Owns the one open core session: its store, its event pump, and its network status.
actor CoreHost: CoreLink {
    nonisolated let events: AsyncStream<ChatEvent>
    private let output: AsyncStream<ChatEvent>.Continuation
    private let session: CoreSession
    private var opening: Task<CorePaths, any Error>?
    private var isSuspended = false
    private var suspensionWaiters: [CheckedContinuation<Void, Never>] = []

    init(session: CoreSession) {
        self.session = session
        (events, output) = AsyncStream.makeStream()
    }

    /// Opens the store once. Callers that arrive meanwhile share the attempt, and a failed attempt
    /// can be repeated.
    func open() async throws -> CorePaths {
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

    private func openStore() async throws -> CorePaths {
        let storage = try CoreStorage.prepare()
        let key = try DatabaseKeychain.key(databaseExists: storage.databaseExists)
        try await session.open(
            CoreStore(path: storage.databasePrefix, key: key, confirmation: .yesUp))
        try storage.protect()
        Task { await pumpEvents() }
        Task { await reportNetwork() }
        return storage.paths
    }

    /// The only reader of core events. The core blocks up to 15 seconds per call, off this actor.
    private func pumpEvents() async {
        while true {
            do {
                guard let reply = try await session.nextEvent() else { continue }
                let event = ChatEvent(json: reply.json)
                if event == .suspended {
                    isSuspended = true
                    stopWaitingForSuspension()
                }
                if event != .other { output.yield(event) }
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
            _ = try? await exchange(WireCommand.networkInfo(info).text)
        }
    }

    // MARK: Suspension

    /// Forgets an earlier suspension, whose event may have arrived after the app came back.
    func willSuspend() {
        isSuspended = false
    }

    func waitUntilSuspended() async {
        if isSuspended { return }
        await withCheckedContinuation { suspensionWaiters.append($0) }
    }

    func stopWaitingForSuspension() {
        suspensionWaiters.forEach { $0.resume() }
        suspensionWaiters = []
    }

    func willResume() {
        isSuspended = false
        stopWaitingForSuspension()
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
