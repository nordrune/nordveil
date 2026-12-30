// SPDX-License-Identifier: AGPL-3.0-only
import CoreBridge
import Foundation

#if canImport(CUpstreamCore)
    import CUpstreamCore
#endif

/// The only entry point to the linked core.
enum UpstreamCore {
    /// False until `make core` has built it.
    static let isLinked: Bool = {
        #if canImport(CUpstreamCore)
            true
        #else
            false
        #endif
    }()

    /// One core, which keeps to the first store it opens. An import runs a second one beside it.
    static func transport() -> any CoreTransport {
        #if canImport(CUpstreamCore)
            UpstreamCoreTransport()
        #else
            preconditionFailure("the core is not linked")
        #endif
    }
}

#if canImport(CUpstreamCore)
    /// The Haskell runtime synchronises access to the controller behind this pointer.
    private struct Controller: @unchecked Sendable {
        let pointer: chat_ctrl
    }

    /// `chat_encrypt_media` and `chat_decrypt_media`. Both change the buffer in place and answer with
    /// an empty text, or with an error that is dropped here.
    private struct UpstreamMediaCipher: MediaCipher {
        let controller: Controller
        /// With the zero that ends a C string.
        let key: [CChar]

        func encrypt(_ buffer: UnsafeMutableRawBufferPointer) -> Bool {
            transform(buffer) { chat_encrypt_media(controller.pointer, $0, $1, $2) }
        }

        func decrypt(_ buffer: UnsafeMutableRawBufferPointer) -> Bool {
            transform(buffer) { chat_decrypt_media($0, $1, $2) }
        }

        private func transform(
            _ buffer: UnsafeMutableRawBufferPointer,
            _ work: (
                UnsafeMutablePointer<CChar>?, UnsafeMutablePointer<CChar>?, Int32
            ) -> UnsafeMutablePointer<CChar>?
        ) -> Bool {
            guard let length = Int32(exactly: buffer.count), let start = buffer.baseAddress else {
                return false
            }
            var key = key
            guard let problem = work(&key, start.assumingMemoryBound(to: CChar.self), length)
            else { return false }
            defer { free(problem) }
            return problem.pointee == 0
        }
    }

    private actor UpstreamCoreTransport: CoreTransport {
        private static let runtime: Void = haskell_init()

        private let commands = DispatchQueue(label: "core.commands", attributes: .concurrent)
        private let events = DispatchQueue(label: "core.events")
        /// Work on whole images in memory, one at a time, so a chat full of photos stays small.
        private let files = DispatchQueue(label: "core.files", qos: .userInitiated)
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

        func writeFile(_ data: Data, to path: String) async throws -> FileKey {
            guard let controller else { throw CoreError.notOpen }
            let length = try Self.length(of: data)
            let reply = await run(on: files) { () -> Data? in
                var path = Array(path.utf8CString)
                return Self.withBytes(of: data) {
                    Self.take(chat_write_file(controller.pointer, &path, $0, length))
                }
            }
            return try CoreFileReply.key(from: reply)
        }

        func encryptFile(from source: String, to path: String) async throws -> FileKey {
            guard let controller else { throw CoreError.notOpen }
            let reply = await run(on: commands) { () -> Data? in
                var source = Array(source.utf8CString)
                var path = Array(path.utf8CString)
                return Self.take(chat_encrypt_file(controller.pointer, &source, &path))
            }
            return try CoreFileReply.key(from: reply)
        }

        func readFile(at path: String, key: FileKey) async throws -> Data {
            try await run(on: files) {
                var path = Array(path.utf8CString)
                var secret = Array(key.key.utf8CString)
                var nonce = Array(key.nonce.utf8CString)
                let buffer = chat_read_file(&path, &secret, &nonce)
                defer { free(buffer) }
                return Result { try CoreFileReply.contents(at: buffer) }
            }.get()
        }

        func decryptFile(at path: String, key: FileKey, to target: String) async throws {
            let problem = await run(on: commands) { () -> Data? in
                var path = Array(path.utf8CString)
                var secret = Array(key.key.utf8CString)
                var nonce = Array(key.nonce.utf8CString)
                var target = Array(target.utf8CString)
                return Self.take(chat_decrypt_file(&path, &secret, &nonce, &target))
            }
            if problem != nil { throw CoreError.fileFailed }
        }

        func resizeImage(_ data: Data, limit: Int32) async throws -> Data {
            let length = try Self.length(of: data)
            let text = await run(on: files) {
                Self.withBytes(of: data) { Self.take(chat_resize_image($0, length, limit, -1)) }
            }
            guard let text, let image = Data(base64Encoded: text) else {
                throw CoreError.fileFailed
            }
            return image
        }

        func imageURI(_ data: Data, limit: Int32) async throws -> String {
            let length = try Self.length(of: data)
            let text = await run(on: files) {
                Self.withBytes(of: data) { Self.take(chat_resize_image_uri($0, length, limit)) }
            }
            guard let text else { throw CoreError.fileFailed }
            return String(decoding: text, as: UTF8.self)
        }

        func mediaCipher(for key: MediaKey) async throws -> any MediaCipher {
            guard let controller else { throw CoreError.notOpen }
            guard !key.rawValue.isEmpty else { throw CoreError.invalidMediaKey }
            return UpstreamMediaCipher(
                controller: controller, key: Array(key.rawValue.utf8CString))
        }

        private static func length(of data: Data) throws -> Int32 {
            guard !data.isEmpty, let length = Int32(exactly: data.count) else {
                throw CoreError.fileFailed
            }
            return length
        }

        /// The C interface takes a mutable pointer and only reads from it.
        private static func withBytes(
            of data: Data, _ body: (UnsafeMutablePointer<CChar>?) -> Data?
        ) -> Data? {
            data.withUnsafeBytes { bytes in
                body(
                    UnsafeMutablePointer(
                        mutating: bytes.baseAddress?.assumingMemoryBound(to: CChar.self)))
            }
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
