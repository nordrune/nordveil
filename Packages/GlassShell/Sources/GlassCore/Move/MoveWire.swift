// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// Why a move stopped. The encryption around it belongs to the system.
public enum MoveFailure: Error, Equatable, Sendable, LocalizedError {
    /// The other iPhone speaks another version of this.
    case otherVersion
    case unreadable
    /// The connection ended in the middle of something.
    case cutShort
    /// What arrived is not the backup that was announced.
    case damaged
    case notEnoughSpace
    /// Someone without the code tried to connect, again and again.
    case tooManyStrangers
    case wrongCode
    case noLocalNetwork
    case unavailable

    public var errorDescription: String? {
        switch self {
        case .otherVersion: "Update Nordveil on both iPhones, then try again."
        case .unreadable: "The other iPhone sent something this version cannot read."
        case .cutShort: "The connection to the other iPhone was lost."
        case .damaged: "The backup did not arrive complete."
        case .notEnoughSpace: "There is not enough free space on this iPhone for your chats."
        case .tooManyStrangers: "Another device tried to connect without the right code."
        case .wrongCode: "This code is no longer valid. Scan the one on the old iPhone again."
        case .noLocalNetwork:
            "Nordveil may not use the local network. Turn it on in Settings > Privacy & Security > "
                + "Local Network."
        case .unavailable: "The local network is not available. Turn on Wi-Fi and try again."
        }
    }
}

/// Goes ahead of the backup.
public struct MoveManifest: Codable, Equatable, Sendable {
    public let archiveBytes: Int64
    /// The backup opens with it. It is never shown, stored, or put into the code.
    public let passphrase: String
    /// Attachments the old iPhone could not add.
    public let skippedFiles: Int

    public init(archiveBytes: Int64, passphrase: String, skippedFiles: Int) {
        self.archiveBytes = archiveBytes
        self.passphrase = passphrase
        self.skippedFiles = skippedFiles
    }

    /// The copy, what is unpacked from it, and the store that is built from that.
    public var neededBytes: Int64 { archiveBytes * 3 }

    var isValid: Bool {
        (Int64(MoveIntake.signature.count)...1 << 50).contains(archiveBytes) && skippedFiles >= 0
            && !passphrase.isEmpty
    }
}

/// One step of the conversation between both iPhones: a version, a kind, the length of the body, and
/// the body.
public enum MoveFrame: Equatable, Sendable {
    case manifest(MoveManifest)
    case chunk(Data)
    /// The old iPhone has sent everything. From here on the new one may take over.
    case eof
    /// The new iPhone has the chats, checked and open.
    case committed
    /// The old iPhone has none any more.
    case erased
    /// The new iPhone did not take the chats, and never will with this code.
    case abort

    static let version: UInt8 = 1
    static let headerLength = 6
    public static let maxChunk = 65_536
    static let maxManifest = 4_096

    fileprivate enum Kind: UInt8 {
        case manifest = 1
        case chunk, eof, committed, erased, abort

        var lengths: ClosedRange<Int> {
            switch self {
            case .manifest: 2...MoveFrame.maxManifest
            case .chunk: 1...MoveFrame.maxChunk
            case .eof, .committed, .erased, .abort: 0...0
            }
        }
    }

    public func encoded() throws -> Data {
        let (kind, body) = try parts()
        guard kind.lengths.contains(body.count) else { throw MoveFailure.unreadable }
        var data = Data([Self.version, kind.rawValue])
        withUnsafeBytes(of: UInt32(body.count).bigEndian) { data.append(contentsOf: $0) }
        data.append(body)
        return data
    }

    private func parts() throws -> (Kind, Data) {
        switch self {
        case .manifest(let manifest): (.manifest, try JSONEncoder().encode(manifest))
        case .chunk(let data): (.chunk, data)
        case .eof: (.eof, Data())
        case .committed: (.committed, Data())
        case .erased: (.erased, Data())
        case .abort: (.abort, Data())
        }
    }

    fileprivate init(_ kind: Kind, _ body: Data) throws {
        switch kind {
        case .manifest:
            guard let manifest = try? JSONDecoder().decode(MoveManifest.self, from: body),
                manifest.isValid
            else { throw MoveFailure.unreadable }
            self = .manifest(manifest)
        case .chunk: self = .chunk(body)
        case .eof: self = .eof
        case .committed: self = .committed
        case .erased: self = .erased
        case .abort: self = .abort
        }
    }
}

/// Cuts a stream into frames. A length is checked before its body is waited for, so nobody can make
/// this hold more than one frame and what arrived with it.
public struct MoveDecoder {
    private var buffer: [UInt8] = []

    public init() {}

    public var isEmpty: Bool { buffer.isEmpty }

    public mutating func append(_ data: Data) { buffer.append(contentsOf: data) }

    /// Nil until a whole frame is here.
    public mutating func next() throws -> MoveFrame? {
        if let version = buffer.first, version != MoveFrame.version {
            throw MoveFailure.otherVersion
        }
        guard buffer.count >= MoveFrame.headerLength else { return nil }
        let length = buffer[2..<MoveFrame.headerLength].reduce(0) { $0 << 8 | Int($1) }
        guard let kind = MoveFrame.Kind(rawValue: buffer[1]), kind.lengths.contains(length) else {
            throw MoveFailure.unreadable
        }
        let end = MoveFrame.headerLength + length
        guard buffer.count >= end else { return nil }
        let body = Data(buffer[MoveFrame.headerLength..<end])
        buffer.removeFirst(end)
        return try MoveFrame(kind, body)
    }
}

/// Counts what arrives against what was announced, and looks at the first bytes.
public struct MoveIntake {
    /// How every ZIP file starts.
    static let signature: [UInt8] = [0x50, 0x4B, 0x03, 0x04]
    private let expected: Int64
    public private(set) var received: Int64 = 0
    private var start: [UInt8] = []

    public init(expecting expected: Int64) { self.expected = expected }

    public mutating func accept(_ chunk: Data) throws {
        guard Int64(chunk.count) <= expected - received else { throw MoveFailure.damaged }
        received += Int64(chunk.count)
        guard start.count < Self.signature.count else { return }
        start.append(contentsOf: chunk.prefix(Self.signature.count - start.count))
        guard Self.signature.starts(with: start) else { throw MoveFailure.damaged }
    }

    public func finish() throws {
        guard received == expected, start == Self.signature else { throw MoveFailure.damaged }
    }
}
