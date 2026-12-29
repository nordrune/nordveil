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
    }

    private let transport: any CoreTransport
    private var state = State.closed

    public init(transport: any CoreTransport) {
        self.transport = transport
    }

    /// Opens the store and runs `setUp`. If that throws, the store is closed again, so a later
    /// call can succeed.
    public func open(
        _ store: CoreStore, setUp: @Sendable () throws -> Void = {}
    ) async throws {
        guard state == .closed else { throw CoreError.alreadyOpen }
        state = .opening
        do {
            let migration = try await transport.open(store)
            guard case .ready = migration else {
                if case .blocked(let tag, _) = migration {
                    throw CoreError.migrationBlocked(tag: tag)
                }
                throw CoreError.noReply
            }
            state = .open
        } catch {
            state = .closed
            throw error
        }
        do {
            try setUp()
        } catch {
            try? await close()
            throw error
        }
    }

    public func send(_ command: String) async throws -> CoreReply {
        guard state == .open else { throw CoreError.notOpen }
        return CoreReply(json: try await transport.send(command))
    }

    /// Next event, or nil after the timeout. One caller should own this loop.
    public func nextEvent() async throws -> CoreReply? {
        guard state == .open else { throw CoreError.notOpen }
        return try await transport.nextEvent(
            timeoutMicroseconds: Self.eventTimeoutMicroseconds
        ).map(CoreReply.init(json:))
    }

    public func close() async throws {
        guard state == .open else { return }
        try await transport.close()
        state = .closed
    }
}
