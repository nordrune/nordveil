// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import CoreBridge

/// Flips every byte and marks the reserved end, so a test sees what the core would have touched.
struct FakeCipher: MediaCipher {
    var works = true

    func encrypt(_ buffer: UnsafeMutableRawBufferPointer) -> Bool {
        guard works else { return false }
        let end = buffer.count - MediaFrames.overhead
        for index in 0..<end { buffer[index] ^= 0xFF }
        for index in end..<buffer.count { buffer[index] = 0xAA }
        return true
    }

    func decrypt(_ buffer: UnsafeMutableRawBufferPointer) -> Bool {
        let end = buffer.count - MediaFrames.overhead
        guard works, buffer[end...].allSatisfy({ $0 == 0xAA }) else { return false }
        for index in 0..<end { buffer[index] ^= 0xFF }
        for index in end..<buffer.count { buffer[index] = 0 }
        return true
    }
}

@Test(arguments: [
    (MediaFrames.Kind.audio, UInt8(0x78), 1), (.video, 0x10, 10), (.video, 0x11, 3),
])
func framesKeepOnlyTheirHeaderReadable(kind: MediaFrames.Kind, first: UInt8, header: Int) throws {
    let frames = MediaFrames(cipher: FakeCipher())
    let frame = Data([first] + (1..<40).map { UInt8($0) })
    let sealed = try #require(frames.seal(frame, kind))
    #expect(sealed.count == frame.count + MediaFrames.overhead)
    #expect(sealed.prefix(header) == frame.prefix(header))
    #expect(sealed[header..<40].elementsEqual(frame[header...].map { $0 ^ 0xFF }))
    #expect(frames.open(sealed, kind) == frame)
    // WebRTC can hand over a slice, whose first index is not zero.
    #expect(frames.open((Data([1, 2]) + sealed).dropFirst(2), kind) == frame)
}

@Test func framesAreDroppedWhenTheCoreRefuses() {
    let frames = MediaFrames(cipher: FakeCipher(works: false))
    #expect(frames.seal(Data(repeating: 1, count: 40), .audio) == nil)
    #expect(frames.open(Data(repeating: 1, count: 40), .audio) == nil)
}

@Test func shortFramesNeverReachTheCore() {
    let frames = MediaFrames(cipher: FakeCipher())
    #expect(frames.seal(Data(), .audio) == nil)
    #expect(frames.seal(Data(repeating: 0, count: 9), .video) == nil)
    #expect(frames.seal(Data([0x78]), .audio)?.count == 29)
    #expect(frames.open(Data(repeating: 1, count: 28), .audio) == nil)
    #expect(frames.open(Data(repeating: 1, count: 30), .video) == nil)
}

@Test func mediaKeysStayOutOfLogs() async throws {
    let key = MediaKey("c2VjcmV0")
    #expect(!"\(key) \(String(reflecting: key))".contains("c2V"))
    var dumped = ""
    dump(key, to: &dumped)
    #expect(!dumped.contains("c2V"))
    let session = CoreSession(transport: MediaTransport())
    await #expect(throws: CoreError.notOpen) { try await session.mediaFrames(for: key) }
}

private struct MediaTransport: CoreTransport {
    func open(_ store: CoreStore) async throws -> CoreMigration {
        CoreMigration(json: Data(#"{"ok":{}}"#.utf8))
    }
    func send(_ command: String) async throws -> Data { Data() }
    func nextEvent(timeoutMicroseconds: Int32) async throws -> Data? { nil }
    func closeStore() async throws {}
    func reopenStore() async throws {}
    func close() async throws {}
    func writeFile(_ data: Data, to path: String) async throws -> FileKey { throw unused }
    func encryptFile(from source: String, to path: String) async throws -> FileKey { throw unused }
    func readFile(at path: String, key: FileKey) async throws -> Data { throw unused }
    func decryptFile(at path: String, key: FileKey, to target: String) async throws {}
    func resizeImage(_ data: Data, limit: Int32) async throws -> Data { data }
    func imageURI(_ data: Data, limit: Int32) async throws -> String { "" }
    func mediaCipher(for key: MediaKey) async throws -> any MediaCipher { FakeCipher() }
    private var unused: CoreError { .fileFailed }
}
