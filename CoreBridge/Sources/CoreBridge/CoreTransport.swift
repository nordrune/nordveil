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
}

/// Byte-level access to the upstream C interface. Implementations add no behaviour of their own.
public protocol CoreTransport: Sendable {
    func open(_ store: CoreStore) async throws -> CoreMigration
    func send(_ command: String) async throws -> Data
    /// Returns nil when no event arrives within the timeout.
    func nextEvent(timeoutMicroseconds: Int32) async throws -> Data?
    func close() async throws
}
