// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// `CryptoFile`: the name of an encrypted file in the core's folder, with the key the core made.
public struct FileSource: Codable, Equatable, Sendable, CustomStringConvertible,
    CustomDebugStringConvertible, CustomReflectable
{
    public struct Arguments: Codable, Equatable, Sendable {
        public let fileKey: String
        public let fileNonce: String
    }

    public let filePath: String
    /// Nil for files of a restored backup that another app kept without encryption.
    public let cryptoArgs: Arguments?

    public init(name: String, key: String, nonce: String) {
        filePath = name
        cryptoArgs = Arguments(fileKey: key, fileNonce: nonce)
    }

    public var description: String { "FileSource(redacted)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// The file of a message, as far as it got.
public struct MessageFile: Identifiable, Equatable, Sendable {
    public enum Transfer: Equatable, Sendable {
        /// Someone sent it, and nobody asked for it yet.
        case offered
        case waiting
        /// Zero to one.
        case moving(Double)
        case done
        case cancelled
        case failed
    }

    /// Photos above this are opened as files, so a wrong or hostile size never fills the memory.
    public static let photoLimit: Int64 = 20_000_000
    /// The same for a voice message. Five minutes take about 1 MB.
    static let voiceLimit: Int64 = 20_000_000
    /// The core refuses more over the network.
    public static let sizeLimit: Int64 = 1_073_741_824

    public let id: Int64
    public let name: String
    public let size: Int64
    public let isOutgoing: Bool
    public let transfer: Transfer
    /// Nil until the whole file is on this device.
    public let source: FileSource?
    /// Above the size the core accepts from this sender.
    public let isRefused: Bool

    public init(
        id: Int64, name: String, size: Int64, isOutgoing: Bool, transfer: Transfer,
        source: FileSource? = nil, isRefused: Bool = false
    ) {
        self.id = id
        self.name = name
        self.size = size
        self.isOutgoing = isOutgoing
        self.transfer = transfer
        self.source = source
        self.isRefused = isRefused
    }

    public var canReceive: Bool { transfer == .offered && !isOutgoing && !isRefused }

    public var canCancel: Bool {
        switch transfer {
        case .waiting, .moving: true
        case .offered, .done, .cancelled, .failed: false
        }
    }

    public var progress: Double? {
        if case .moving(let part) = transfer { part } else { nil }
    }

    /// Size and state in one line.
    public var detail: String {
        let size = size.formatted(.byteCount(style: .file))
        let state: String? =
            switch transfer {
            case .offered where isRefused: "Too large"
            case .offered, .done: nil
            case .waiting: isOutgoing ? "Sending" : "Waiting"
            case .moving(let part): part.formatted(.percent.precision(.fractionLength(0)))
            case .cancelled: "Cancelled"
            case .failed: isOutgoing ? "Not sent" : "Not received"
            }
        return [size, state].compactMap(\.self).joined(separator: ", ")
    }

    /// Keeps the further state when a late reply arrives after the events that followed it. A
    /// cancelled download goes back through `offered`, so starting it again still shows.
    func replacing(_ old: MessageFile) -> MessageFile {
        switch (old.transfer, transfer) {
        case (.done, .offered), (.done, .waiting), (.done, .moving), (.moving, .waiting): old
        default: self
        }
    }
}

/// An encrypted attachment that waits in the composer.
public struct StagedFile: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// With the small picture that is sent inside the message, as a data URI.
        case photo(preview: String)
        case video(preview: String, seconds: Int)
        case voice(seconds: Int)
        case file
    }

    public let source: FileSource
    public let kind: Kind
    public let size: Int64

    public init(source: FileSource, kind: Kind, size: Int64) {
        self.source = source
        self.kind = kind
        self.size = size
    }

    public var name: String { source.filePath }

    public var preview: Data? {
        switch kind {
        case .photo(let uri), .video(let uri, _): DataURI.contents(of: uri)
        case .voice, .file: nil
        }
    }
}

enum DataURI {
    static func contents(of uri: String) -> Data? {
        guard uri.hasPrefix("data:image/"), let comma = uri.firstIndex(of: ","),
            uri[..<comma].hasSuffix(";base64")
        else { return nil }
        return Data(base64Encoded: String(uri[uri.index(after: comma)...]))
    }
}

public enum FileName {
    /// One plain name, whatever the other side called the file.
    public static func safe(_ name: String) -> String {
        let last = name.split(whereSeparator: { "/\\:".contains($0) }).last.map(String.init) ?? ""
        let plain = String(
            last.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
                .map(Character.init)
        ).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
        guard !plain.isEmpty else { return "file" }
        guard plain.utf8.count > 200 else { return plain }
        let kind = plain.split(separator: ".").last.map(String.init) ?? ""
        let short = String(plain.prefix(40))
        return kind.isEmpty || kind.count > 10 ? short : "\(short).\(kind)"
    }

    /// Kinds the system's viewer shows without following links inside them. A web page or an office
    /// file could load something from the sender's server and show it the IP address.
    public static func hasSafePreview(_ name: String) -> Bool {
        guard let dot = name.lastIndex(of: ".") else { return false }
        return previewable.contains(name[name.index(after: dot)...].lowercased())
    }

    private static let previewable: Set = [
        "pdf", "txt", "md", "csv", "json", "log", "jpg", "jpeg", "png", "heic", "gif", "webp",
        "mp4", "mov", "m4v", "m4a", "mp3", "aac", "wav",
    ]

    /// Containers the system plays.
    static func isVideo(_ name: String) -> Bool {
        ["mp4", "mov", "m4v"].contains { name.lowercased().hasSuffix(".\($0)") }
    }

    /// `name`, or the first of `name_1`, `name_2` that is free.
    public static func unique(_ name: String, isTaken: (String) -> Bool) -> String {
        guard isTaken(name) else { return name }
        let dot = name.lastIndex(of: ".") ?? name.endIndex
        var number = 1
        func candidate() -> String { "\(name[..<dot])_\(number)\(name[dot...])" }
        while isTaken(candidate()) { number += 1 }
        return candidate()
    }

    /// The name upstream's apps give a photo, in UTC. The original name can say where it is from.
    public static func photo(at date: Date, isPNG: Bool) -> String {
        "IMG_\(stamp(date)).\(isPNG ? "png" : "jpg")"
    }

    static func voice(at date: Date) -> String { "voice_\(stamp(date)).m4a" }
    static func video(at date: Date) -> String { "video_\(stamp(date)).mp4" }

    private static func stamp(_ date: Date) -> String {
        let digits = date.formatted(.iso8601.dateSeparator(.omitted).timeSeparator(.omitted))
            .filter(\.isNumber)
        return "\(digits.prefix(8))_\(digits.dropFirst(8).prefix(6))"
    }
}
