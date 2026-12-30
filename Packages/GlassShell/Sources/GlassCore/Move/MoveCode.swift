// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// What the QR code on the old iPhone says: which service to look for, and the key that both sides
/// prove to each other. Only the service ID is ever announced. Both are random and good for one try.
public struct MoveCode: Equatable, Sendable {
    public static let serviceByteCount = 8
    public static let keyByteCount = 32
    private static let prefix = "nordveil-move://v1/"
    private static let idLength = serviceByteCount * 2
    /// Base64url without padding.
    private static let keyLength = 43

    public let serviceID: String
    public let key: Data

    /// Nil when the bytes do not have the right count.
    public init?(service: [UInt8], key: [UInt8]) {
        guard service.count == Self.serviceByteCount, key.count == Self.keyByteCount else {
            return nil
        }
        serviceID = DatabaseKeyPolicy.passphrase(from: service)
        self.key = Data(key)
    }

    /// Accepts exactly what `text` writes and nothing close to it.
    public init?(_ text: String) {
        let bytes = Array(text.utf8)
        let prefix = Array(Self.prefix.utf8)
        guard bytes.count == prefix.count + Self.idLength + 1 + Self.keyLength,
            bytes.starts(with: prefix)
        else { return nil }
        let id = bytes.dropFirst(prefix.count).prefix(Self.idLength)
        let key = bytes.suffix(Self.keyLength)
        let isHex = id.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
        guard isHex, bytes[prefix.count + Self.idLength] == UInt8(ascii: "/"),
            let data = Self.decode(String(decoding: key, as: UTF8.self)),
            data.count == Self.keyByteCount
        else { return nil }
        serviceID = String(decoding: id, as: UTF8.self)
        self.key = data
        // Other letters at the end can stand for the same bytes.
        guard self.text == text else { return nil }
    }

    public var text: String { "\(Self.prefix)\(serviceID)/\(Self.encode(key))" }

    private static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func decode(_ text: String) -> Data? {
        guard !text.contains(where: { "+/=".contains($0) }) else { return nil }
        let standard = text.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: standard + "=")
    }
}

/// Keeps the key out of logs and crash messages.
extension MoveCode: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "MoveCode" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: []) }
}
