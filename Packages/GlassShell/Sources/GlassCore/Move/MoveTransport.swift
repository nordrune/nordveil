// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// The way between two iPhones. The system encrypts it with the key in the code.
public protocol MoveTransport: Sendable {
    func makeCode() throws -> MoveCode
    /// Announces the service, and returns the first iPhone that knows the key. Takes no other after it.
    func accept(_ code: MoveCode) async throws -> any MoveChannel
    /// Looks for the service until it is there or the task is cancelled.
    func connect(_ code: MoveCode) async throws -> any MoveChannel
    /// Nil when the system does not say.
    func freeBytes() -> Int64?
}

/// One connection. Cancelling a call ends it.
public protocol MoveChannel: Sendable {
    func send(_ data: Data) async throws
    /// At most `MoveFrame.maxChunk` bytes. Nil when the other side has closed.
    func receive() async throws -> Data?
    /// Lets out what was sent, then ends the connection.
    func close() async
}

extension MoveChannel {
    func send(_ frame: MoveFrame) async throws { try await send(frame.encoded()) }
}

/// The frames that come in on a channel.
actor MoveReader {
    private let channel: any MoveChannel
    private var decoder = MoveDecoder()

    init(_ channel: any MoveChannel) { self.channel = channel }

    /// Throws at the end, because every conversation ends with a frame.
    func next() async throws -> MoveFrame {
        while true {
            if let frame = try decoder.next() { return frame }
            guard let data = try await channel.receive() else { throw MoveFailure.cutShort }
            decoder.append(data)
        }
    }
}

/// The backup from file to file, one chunk at a time.
enum MoveStream {
    typealias Report = @MainActor @Sendable (Int64) -> Void

    static func size(of file: URL) throws -> Int64 {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        return Int64(try handle.seekToEnd())
    }

    /// Everything but `eof`.
    @concurrent
    static func send(
        _ file: URL, _ manifest: MoveManifest, to channel: any MoveChannel, report: Report
    ) async throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        try await channel.send(.manifest(manifest))
        var steps = Steps(total: manifest.archiveBytes)
        var sent: Int64 = 0
        while let chunk = try handle.read(upToCount: MoveFrame.maxChunk), !chunk.isEmpty {
            try Task.checkCancellation()
            try await channel.send(.chunk(chunk))
            sent += Int64(chunk.count)
            if steps.isNew(sent) { await report(sent) }
        }
        guard sent == manifest.archiveBytes else { throw MoveFailure.damaged }
    }

    /// Returns after `eof`, when the file is complete and on the disk.
    @concurrent
    static func receive(
        _ manifest: MoveManifest, from reader: MoveReader, into file: URL, report: Report
    ) async throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        var intake = MoveIntake(expecting: manifest.archiveBytes)
        var steps = Steps(total: manifest.archiveBytes)
        while true {
            try Task.checkCancellation()
            switch try await reader.next() {
            case .chunk(let data):
                try intake.accept(data)
                try handle.write(contentsOf: data)
                if steps.isNew(intake.received) { await report(intake.received) }
            case .eof:
                try intake.finish()
                return try handle.synchronize()
            default: throw MoveFailure.unreadable
            }
        }
    }

    /// The views need no more than this many updates.
    private struct Steps {
        private static let count: Int64 = 200
        private let size: Int64
        private var last: Int64 = 0

        init(total: Int64) { size = max(1, total / Self.count) }

        mutating func isNew(_ bytes: Int64) -> Bool {
            guard bytes / size != last else { return false }
            last = bytes / size
            return true
        }
    }
}
