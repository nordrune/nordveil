// SPDX-License-Identifier: AGPL-3.0-only
import CoreBridge
import Foundation

#if canImport(CUpstreamCore)
    import CUpstreamCore
#endif

/// The only entry point to the linked core. Returns nil until `make core` has built it.
enum UpstreamCore {
    static func makeTransport() -> (any CoreTransport)? {
        #if canImport(CUpstreamCore)
            UpstreamCoreTransport()
        #else
            nil
        #endif
    }
}

#if canImport(CUpstreamCore)
    /// The Haskell runtime synchronises access to the controller behind this pointer.
    private struct Controller: @unchecked Sendable {
        let pointer: chat_ctrl
    }

    private actor UpstreamCoreTransport: CoreTransport {
        private static let runtime: Void = haskell_init()

        private let commands = DispatchQueue(label: "core.commands", attributes: .concurrent)
        private let events = DispatchQueue(label: "core.events")
        private var controller: Controller?

        func open(_ store: CoreStore) async throws -> CoreMigration {
            guard controller == nil else { throw CoreError.alreadyOpen }
            let (json, opened) = await run(on: commands) { () -> (Data?, Controller?) in
                _ = Self.runtime
                var path = Array(store.path.utf8CString)
                var key = Array(store.key.rawValue.utf8CString)
                var confirmation = Array(store.confirmation.rawValue.utf8CString)
                var pointer: chat_ctrl?
                let reply = chat_migrate_init_key(&path, &key, 1, &confirmation, 0, &pointer)
                return (Self.take(reply), pointer.map(Controller.init(pointer:)))
            }
            guard let json else { throw CoreError.noReply }
            let migration = CoreMigration(json: json)
            if case .ready = migration {
                guard let opened else { throw CoreError.noReply }
                controller = opened
            }
            return migration
        }

        func send(_ command: String) async throws -> Data {
            guard let controller else { throw CoreError.notOpen }
            let reply = await run(on: commands) { () -> Data? in
                var bytes = Array(command.utf8CString)
                return Self.take(chat_send_cmd_retry(controller.pointer, &bytes, 0))
            }
            guard let reply else { throw CoreError.noReply }
            return reply
        }

        func nextEvent(timeoutMicroseconds: Int32) async throws -> Data? {
            guard let controller else { throw CoreError.notOpen }
            return await run(on: events) {
                Self.take(chat_recv_msg_wait(controller.pointer, timeoutMicroseconds))
            }
        }

        func closeStore() async throws {
            guard let controller else { return }
            let message = await run(on: commands) {
                Self.take(chat_close_store(controller.pointer))
            }
            if let message {
                throw CoreError.closeFailed(String(decoding: message, as: UTF8.self))
            }
        }

        func reopenStore() async throws {
            guard let controller else { throw CoreError.notOpen }
            let message = await run(on: commands) {
                Self.take(chat_reopen_store(controller.pointer))
            }
            if let message {
                throw CoreError.reopenFailed(String(decoding: message, as: UTF8.self))
            }
        }

        func close() async throws {
            try await closeStore()
            controller = nil
        }

        /// Copies a C string returned by the core and frees it. Empty strings become nil.
        private static func take(_ string: UnsafeMutablePointer<CChar>?) -> Data? {
            guard let string else { return nil }
            defer { free(string) }
            let length = strlen(string)
            return length == 0 ? nil : Data(bytes: string, count: length)
        }

        private func run<Value: Sendable>(
            on queue: DispatchQueue,
            _ work: @escaping @Sendable () -> Value
        ) async -> Value {
            await withCheckedContinuation { continuation in
                queue.async { continuation.resume(returning: work()) }
            }
        }
    }
#endif
