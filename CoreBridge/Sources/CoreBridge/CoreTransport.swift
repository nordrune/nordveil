// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// Passphrase for the core's database. The core does all the encryption.
public struct DatabaseKey: Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    public let rawValue: String

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    public var description: String { "DatabaseKey(redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// How the core may treat pending database migrations.
public enum MigrationConfirmation: String, Sendable {
    case yesUp
    case yesUpDown
    case error
}

public struct CoreStore: Sendable {
    /// Path prefix. The core appends its own database file suffixes.
    public let path: String
    public let key: DatabaseKey
    public let confirmation: MigrationConfirmation

    public init(path: String, key: DatabaseKey, confirmation: MigrationConfirmation = .error) {
        self.path = path
        self.key = key
        self.confirmation = confirmation
    }
}

public enum CoreError: Error, Equatable {
    case notOpen
    case alreadyOpen
    case noReply
    case migrationBlocked(tag: String)
    case closeFailed(String)
    case reopenFailed(String)
    case fileFailed
    case invalidMediaKey
}

extension CoreError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notOpen: "The chat database is not open."
        case .alreadyOpen: "The chat database is already open."
        case .noReply: "The core did not answer."
        case .migrationBlocked("errorNotADatabase"):
            "The chat database cannot be opened with the stored passphrase."
        case .migrationBlocked(let tag): "The chat database could not be opened (\(tag))."
        case .closeFailed: "The chat database could not be closed."
        case .reopenFailed: "The chat database could not be opened again."
        case .fileFailed: "The file could not be read or written."
        case .invalidMediaKey: "The call could not be encrypted."
        }
    }
}

/// Byte-level access to the upstream C interface. Implementations add no behaviour of their own.
public protocol CoreTransport: Sendable {
    func open(_ store: CoreStore) async throws -> CoreMigration
    func send(_ command: String) async throws -> Data
    /// Returns nil when no event arrives within the timeout.
    func nextEvent(timeoutMicroseconds: Int32) async throws -> Data?
    /// Closes the database files and keeps the controller. Events can still be read. Repeating it is
    /// harmless, but it must not overlap another store call.
    func closeStore() async throws
    /// Opens the files again with the key the core kept. The same rules apply.
    func reopenStore() async throws
    /// Closes the files and drops the controller.
    func close() async throws

    /// Encrypts `data` with a new key into the file at `path`.
    func writeFile(_ data: Data, to path: String) async throws -> FileKey
    /// Encrypts one file into another with a new key.
    func encryptFile(from source: String, to path: String) async throws -> FileKey
    /// Decrypts a file into memory only.
    func readFile(at path: String, key: FileKey) async throws -> Data
    /// Decrypts a file into another one. The caller protects and deletes that one.
    func decryptFile(at path: String, key: FileKey, to target: String) async throws
    /// A JPEG or PNG of at most `limit` bytes, without the metadata of the original.
    func resizeImage(_ data: Data, limit: Int32) async throws -> Data
    /// The same as a data URI of at most `limit` characters.
    func imageURI(_ data: Data, limit: Int32) async throws -> String

    /// Encrypts and decrypts the frames of one call. It outlives a closed store.
    func mediaCipher(for key: MediaKey) async throws -> any MediaCipher
}
