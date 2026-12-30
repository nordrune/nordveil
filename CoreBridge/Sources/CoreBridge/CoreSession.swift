// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// Owns the open or closed state of one core controller and forwards commands and events verbatim.
public actor CoreSession {
    /// Upstream's app polls with the same 15 second wait.
    public static let eventTimeoutMicroseconds: Int32 = 15_000_000

    private enum State {
        case closed
        case opening
        case open
        /// The controller lives and still delivers events, but takes no commands.
        case storeClosed
    }

    private let transport: any CoreTransport
    private var state = State.closed
    /// Set from `closeStore` until `reopenStore`, so nothing opens the files in between.
    private var isPaused = false
    private var isStoreBusy = false
    private var storeWaiters: [CheckedContinuation<Void, Never>] = []

    public init(transport: any CoreTransport) {
        self.transport = transport
    }

    /// Opens the store and runs `setUp`. If that throws, the store is closed again, so a later
    /// call can succeed.
    public func open(
        _ store: CoreStore, setUp: @Sendable () throws -> Void = {}
    ) async throws {
        guard state == .closed else { throw CoreError.alreadyOpen }
        guard !isPaused else { throw CoreError.notOpen }
        state = .opening
        await lockStore()
        defer { unlockStore() }
        do {
            let migration = try await transport.open(store)
            guard case .ready = migration else {
                if case .blocked(let tag, _) = migration {
                    throw CoreError.migrationBlocked(tag: tag)
                }
                throw CoreError.noReply
            }
        } catch {
            state = .closed
            throw error
        }
        do {
            try setUp()
        } catch {
            state = .open
            try? await tearDown()
            throw error
        }
        // A `closeStore` that arrived meanwhile waits for the lock and closes the files next.
        state = isPaused ? .storeClosed : .open
    }

    public func send(_ command: String) async throws -> CoreReply {
        guard state == .open else { throw CoreError.notOpen }
        return CoreReply(json: try await transport.send(command))
    }

    // MARK: Files

    public func writeFile(_ data: Data, to path: String) async throws -> FileKey {
        try await openTransport().writeFile(data, to: path)
    }

    public func encryptFile(from source: String, to path: String) async throws -> FileKey {
        try await openTransport().encryptFile(from: source, to: path)
    }

    public func readFile(at path: String, key: FileKey) async throws -> Data {
        try await openTransport().readFile(at: path, key: key)
    }

    public func decryptFile(at path: String, key: FileKey, to target: String) async throws {
        try await openTransport().decryptFile(at: path, key: key, to: target)
    }

    public func resizeImage(_ data: Data, limit: Int32) async throws -> Data {
        try await openTransport().resizeImage(data, limit: limit)
    }

    public func imageURI(_ data: Data, limit: Int32) async throws -> String {
        try await openTransport().imageURI(data, limit: limit)
    }

    /// Files are not touched while the store is closed, because the app is on its way out then.
    private func openTransport() throws -> any CoreTransport {
        guard state == .open else { throw CoreError.notOpen }
        return transport
    }

    // MARK: Events

    /// Next event, or nil after the timeout. One caller should own this loop.
    public func nextEvent() async throws -> CoreReply? {
        guard state == .open || state == .storeClosed else { throw CoreError.notOpen }
        return try await transport.nextEvent(
            timeoutMicroseconds: Self.eventTimeoutMicroseconds
        ).map(CoreReply.init(json:))
    }

    /// Releases the database files until `reopenStore`. Waits for an open that is still running.
    public func closeStore() async throws {
        isPaused = true
        await lockStore()
        defer { unlockStore() }
        guard isPaused, state != .closed else { return }
        state = .storeClosed
        try await transport.closeStore()
    }

    public func reopenStore() async throws {
        isPaused = false
        try await ensureStoreIsOpen()
    }

    /// Repeats a reopen that failed. Throws while the store is meant to stay closed.
    public func ensureStoreIsOpen() async throws {
        await lockStore()
        defer { unlockStore() }
        guard !isPaused else { throw CoreError.notOpen }
        guard state == .storeClosed else { return }
        try await transport.reopenStore()
        if !isPaused { state = .open }
    }

    /// Ends the session. Only a new `open` brings it back.
    public func close() async throws {
        await lockStore()
        defer { unlockStore() }
        try await tearDown()
    }

    private func tearDown() async throws {
        guard state == .open || state == .storeClosed else { return }
        try await transport.close()
        state = .closed
    }

    /// The core does not guard against two store calls at once, so they take turns in order.
    private func lockStore() async {
        guard isStoreBusy else {
            isStoreBusy = true
            return
        }
        await withCheckedContinuation { storeWaiters.append($0) }
    }

    private func unlockStore() {
        if storeWaiters.isEmpty {
            isStoreBusy = false
        } else {
            storeWaiters.removeFirst().resume()
        }
    }
}
