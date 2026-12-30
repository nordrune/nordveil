// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// The key of one call as the core reported it.
public struct MediaKey: Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    public let rawValue: String

    public init(_ rawValue: String) { self.rawValue = rawValue }

    public var description: String { "MediaKey(redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// The core's frame encryption. Called on the threads of WebRTC, so it does not wait for anyone. The
/// last `MediaFrames.overhead` bytes of a buffer belong to the core. False leaves nothing usable.
public protocol MediaCipher: Sendable {
    func encrypt(_ buffer: UnsafeMutableRawBufferPointer) -> Bool
    func decrypt(_ buffer: UnsafeMutableRawBufferPointer) -> Bool
}

/// Lays out the frames of a call like upstream's apps: the first bytes stay readable for WebRTC's
/// packetizer, and the core encrypts the rest.
public struct MediaFrames: Sendable {
    public enum Kind: Sendable {
        case audio
        case video
    }

    /// What the core adds to a frame: a tag of 16 bytes and a nonce of 12.
    public static let overhead = 28

    private let cipher: any MediaCipher

    public init(cipher: any MediaCipher) { self.cipher = cipher }

    /// Nil drops the frame. It is never sent as it was.
    public func seal(_ frame: Data, _ kind: Kind) -> Data? {
        guard let header = Self.header(of: frame, kind), frame.count >= header else { return nil }
        var sealed = frame + Data(count: Self.overhead)
        return transform(&sealed, after: header, cipher.encrypt) ? sealed : nil
    }

    public func open(_ frame: Data, _ kind: Kind) -> Data? {
        guard let header = Self.header(of: frame, kind), frame.count >= header + Self.overhead
        else { return nil }
        var opened = Data(frame)
        guard transform(&opened, after: header, cipher.decrypt) else { return nil }
        return opened.dropLast(Self.overhead)
    }

    private func transform(
        _ frame: inout Data, after header: Int, _ work: (UnsafeMutableRawBufferPointer) -> Bool
    ) -> Bool {
        frame.withUnsafeMutableBytes { bytes in
            work(UnsafeMutableRawBufferPointer(rebasing: bytes[header...]))
        }
    }

    /// The Opus table of contents, or the VP8 payload header, which is longer in a key frame.
    private static func header(of frame: Data, _ kind: Kind) -> Int? {
        guard let first = frame.first else { return nil }
        return switch kind {
        case .audio: 1
        case .video: first & 1 == 0 ? 10 : 3
        }
    }
}
