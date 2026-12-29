// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// Decides where the database passphrase comes from.
public enum DatabaseKeyPolicy: Equatable, Sendable {
    case useStored
    case create
    /// A database without its passphrase. A new one could never open it, so nothing is replaced.
    case lost

    public init(hasStoredKey: Bool, databaseExists: Bool) {
        self = hasStoredKey ? .useStored : databaseExists ? .lost : .create
    }

    public static let byteCount = 32

    public static func passphrase(from bytes: [UInt8]) -> String {
        bytes.map { byte in
            let digits = String(byte, radix: 16)
            return digits.count == 1 ? "0" + digits : digits
        }.joined()
    }
}
