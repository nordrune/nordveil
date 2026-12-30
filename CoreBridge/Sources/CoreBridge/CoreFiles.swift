// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// Key and nonce the core made for one file. The core does all the encryption.
public struct FileKey: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    public let key: String
    public let nonce: String

    public init(key: String, nonce: String) {
        self.key = key
        self.nonce = nonce
    }

    public var description: String { "FileKey(redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// The two reply forms of the core's file functions. Their error texts name paths, so they are
/// dropped here and never shown or logged.
public enum CoreFileReply {
    static let headerLength = 5

    /// `chat_write_file` and `chat_encrypt_file` answer with JSON.
    public static func key(from json: Data?) throws -> FileKey {
        guard let json, let result = CoreReply.object(json)?["result"] as? [String: Any],
            let arguments = result["cryptoArgs"] as? [String: Any],
            let key = arguments["fileKey"] as? String, let nonce = arguments["fileNonce"] as? String
        else { throw CoreError.fileFailed }
        return FileKey(key: key, nonce: nonce)
    }

    /// `chat_read_file` answers with a status byte, a length in the byte order of the device, and
    /// that many bytes. Any status but zero is an error text.
    public static func contents(at buffer: UnsafeRawPointer?) throws -> Data {
        guard let buffer, buffer.load(as: UInt8.self) == 0 else { throw CoreError.fileFailed }
        let length = Int(buffer.loadUnaligned(fromByteOffset: 1, as: UInt32.self))
        return Data(bytes: buffer + headerLength, count: length)
    }
}
