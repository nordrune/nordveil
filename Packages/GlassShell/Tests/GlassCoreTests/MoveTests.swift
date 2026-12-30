// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

private let service = [UInt8](0..<8)
private let key = [UInt8](repeating: 0xFB, count: 32)
private let manifest = MoveManifest(archiveBytes: 9, passphrase: "00ff", skippedFiles: 2)

func moveCode(_ seed: UInt8 = 1) -> MoveCode {
    MoveCode(
        service: [UInt8](repeating: seed, count: 8), key: [UInt8](repeating: seed, count: 32))!
}

@Suite struct MoveCodeTests {
    private let text = MoveCode(service: service, key: key)!.text

    @Test func codeSurvivesTheCamera() throws {
        let code = try #require(MoveCode(text))
        #expect(text.hasPrefix("nordveil-move://v1/0001020304050607/"))
        #expect(code.key == Data(key) && code.serviceID == "0001020304050607")
        #expect(!text.contains("+") && !text.contains("=") && text.contains("-"))
        #expect(MoveCode(service: [1], key: key) == nil)
        #expect(MoveCode(service: service, key: [1]) == nil)
    }

    @Test func nothingElseIsACode() {
        let id = "0001020304050607"
        let bad = [
            "", "nordveil-move://v1/", "https://example.org/#a",
            text.replacingOccurrences(of: "v1", with: "v2"),
            text.replacingOccurrences(of: "nordveil-move", with: "NORDVEIL-MOVE"),
            text.replacingOccurrences(of: id, with: "000102030405060G"),
            text.replacingOccurrences(of: id, with: "000102030405060A"),
            text.replacingOccurrences(of: id + "/", with: id + "0"),
            text.replacingOccurrences(of: "-", with: "+"),
            text.replacingOccurrences(of: "-", with: "é"),
            text + "=", text + "\n", " " + text, String(text.dropLast()),
            // Stands for the same bytes, but nobody writes it like this.
            String(text.dropLast()) + "t",
        ]
        for text in bad { #expect(MoveCode(text) == nil, "\(text)") }
    }

    @Test func keyStaysOutOfLogs() {
        var dumped = ""
        dump(MoveOut.Phase.waiting(moveCode()), to: &dumped)
        #expect(!dumped.contains("0101") && !"\(moveCode())".contains("0101"))
    }
}

@Suite struct MoveWireTests {
    private static let frames: [MoveFrame] = [
        .manifest(manifest), .chunk(Data([1])), .chunk(Data(count: MoveFrame.maxChunk)), .eof,
        .committed, .erased, .abort,
    ]

    /// The network cuts the stream anywhere.
    @Test(arguments: [1, 5, 7, 4_096, 200_000])
    func framesSurviveAnyCut(size: Int) throws {
        let stream = try Self.frames.reduce(into: Data()) { $0.append(try $1.encoded()) }
        var decoder = MoveDecoder()
        var found: [MoveFrame] = []
        for start in stride(from: 0, to: stream.count, by: size) {
            decoder.append(stream[start..<min(start + size, stream.count)])
            while let frame = try decoder.next() { found.append(frame) }
        }
        #expect(found == Self.frames && decoder.isEmpty)
    }

    @Test func truncatedFrameIsNotAFrame() throws {
        var decoder = MoveDecoder()
        decoder.append(try MoveFrame.chunk(Data(count: 100)).encoded().dropLast())
        #expect(try decoder.next() == nil && !decoder.isEmpty)
    }

    /// The header alone is enough to refuse, before anything is kept for the body.
    @Test(arguments: [
        ([1, 2, 0, 1, 0, 1], MoveFailure.unreadable),
        ([1, 2, 0xFF, 0xFF, 0xFF, 0xFF], .unreadable),
        ([1, 1, 0, 0, 0x10, 1], .unreadable), ([1, 2, 0, 0, 0, 0], .unreadable),
        ([1, 3, 0, 0, 0, 1], .unreadable), ([1, 9, 0, 0, 0, 0], .unreadable), ([2], .otherVersion),
    ])
    func badHeaderIsRefused(header: [UInt8], failure: MoveFailure) {
        var decoder = MoveDecoder()
        decoder.append(Data(header))
        #expect(throws: failure) { try decoder.next() }
    }

    @Test func oversizedFramesAreNeverSent() {
        #expect(throws: MoveFailure.unreadable) {
            try MoveFrame.chunk(Data(count: MoveFrame.maxChunk + 1)).encoded()
        }
        let long = String(repeating: "a", count: 5_000)
        #expect(throws: MoveFailure.unreadable) {
            try MoveFrame.manifest(
                MoveManifest(archiveBytes: 9, passphrase: long, skippedFiles: 0)
            ).encoded()
        }
    }

    @Test(arguments: [
        MoveManifest(archiveBytes: -1, passphrase: "a", skippedFiles: 0),
        MoveManifest(archiveBytes: .max, passphrase: "a", skippedFiles: 0),
        MoveManifest(archiveBytes: 9, passphrase: "", skippedFiles: 0),
        MoveManifest(archiveBytes: 9, passphrase: "a", skippedFiles: -1),
    ])
    func impossibleManifestIsRefused(manifest: MoveManifest) throws {
        var decoder = MoveDecoder()
        decoder.append(try MoveFrame.manifest(manifest).encoded())
        #expect(throws: MoveFailure.unreadable) { try decoder.next() }
    }

    @Test func onlyTheAnnouncedArchiveIsAccepted() throws {
        let zip = Data(MoveIntake.signature)
        var whole = MoveIntake(expecting: 6)
        for byte in zip + Data([7, 8]) { try whole.accept(Data([byte])) }
        try whole.finish()
        #expect(throws: MoveFailure.damaged) { try whole.accept(Data([9])) }
        var short = MoveIntake(expecting: 6)
        try short.accept(zip)
        #expect(throws: MoveFailure.damaged) { try short.finish() }
        var other = MoveIntake(expecting: 6)
        #expect(throws: MoveFailure.damaged) { try other.accept(Data([0x50, 0x4C])) }
    }
}

@Suite struct MoveOutTests {
    private func state(_ events: MoveOut.Event...) -> MoveOut {
        events.reduce(into: MoveOut()) { _ = $0.reduce($1) }
    }
    private let code = moveCode()

    @Test func chatsGoOnlyAfterTheOtherSideGaveItsWord() {
        var move = state(.begin, .exported(skippedFiles: 2), .offered(code), .joined(total: 10))
        #expect(move.skippedFiles == 2 && move.holdsCore && !move.isSealed)
        #expect(move.reduce(.committed) == nil, "It cannot have everything yet")
        #expect(move.reduce(.sent(10)) == nil)
        #expect(move.phase == .sending(MoveProgress(done: 10, total: 10)))
        _ = move.reduce(.sealed)
        #expect(move.isSealed && move.reduce(.cancelled) == nil, "Too late to take it back")
        #expect(move.reduce(.committed) == .eraseStore)
        #expect(move.reduce(.linkLost(reason: "")) == nil && move.phase == .erasing)
        _ = move.reduce(.erased)
        #expect(move.phase == .erased && !move.holdsCore)
    }

    @Test func cancellingBeforeTheEndStartsTheCoreAgain() {
        for var move in [
            state(.begin), state(.begin, .offered(code)),
            state(.begin, .offered(code), .joined(total: 10)),
            state(.begin, .offered(code), .joined(total: 10), .linkLost(reason: "")),
        ] {
            #expect(move.reduce(.cancelled) == .resumeCore)
            #expect(move.phase == .idle && !move.holdsCore)
        }
        var idle = MoveOut()
        #expect(idle.reduce(.cancelled) == nil)
    }

    @Test func linkLostWhileSendingCanBeTriedAgain() {
        var move = state(
            .begin, .exported(skippedFiles: 0), .offered(code), .joined(total: 10),
            .linkLost(reason: "gone"))
        #expect(move.phase == .interrupted(reason: "gone") && move.holdsCore && !move.isSealed)
        _ = move.reduce(.offered(moveCode(2)))
        #expect(move.phase == .waiting(moveCode(2)))
    }

    @Test func linkLostAfterTheEndAsksTheOwner() {
        let lost = state(
            .begin, .offered(code), .joined(total: 10), .sealed, .linkLost(reason: ""))
        #expect(lost.phase == .unconfirmed && lost.holdsCore)
        var kept = lost
        #expect(kept.reduce(.keepChosen) == .resumeCore && kept.phase == .idle)
        var erased = lost
        #expect(erased.reduce(.eraseChosen) == .eraseStore)
        _ = erased.reduce(.eraseFailed)
        #expect(erased.reduce(.keepChosen) == nil, "The other iPhone runs them")
        #expect(erased.reduce(.eraseChosen) == .eraseStore)
        #expect(state(.foundUnconfirmed).phase == .unconfirmed)
    }

    @Test func refusedBackupGoesOnHere() {
        var move = state(.begin, .offered(code), .joined(total: 10), .sealed)
        #expect(move.reduce(.refused) == .resumeCore)
        #expect(move.phase == .refused && !move.holdsCore)
        _ = move.reduce(.begin)
        #expect(move.phase == .preparing)
    }
}

@Suite struct RetiredStoreTests {
    private struct Refusal: Error {}
    private let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    private var live: URL { root.appending(path: "Nordveil") }

    private func fill() throws {
        let files = live.appending(path: "files")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        for file in [live.appending(path: "chat_chat.db"), files.appending(path: "a.jpg")] {
            try Data("secret".utf8).write(to: file)
        }
    }
    private func left() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: root.path())
    }

    @Test func nothingIsLeft() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try fill()
        let mark = MoveMark(in: live)
        try mark.set(protection: nil)
        #expect(mark.exists)
        var isKeyGone = false
        try RetiredStore(of: live).retire()
        #expect(!mark.exists && !FileManager.default.fileExists(atPath: live.path()))
        try RetiredStore(of: live).finish { isKeyGone = true }
        #expect(try isKeyGone && left().isEmpty)
    }

    @Test func keyGoesBeforeTheFiles() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try fill()
        let store = RetiredStore(of: live)
        try store.retire()
        let retired = root.appending(path: "Nordveil-erased")
        var remaining = 0
        try store.finish {
            remaining = try FileManager.default.contentsOfDirectory(atPath: retired.path()).count
        }
        #expect(try remaining == 2 && left().isEmpty)
    }

    @Test func whatFailedIsTriedAgain() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try fill()
        let store = RetiredStore(of: live)
        try store.finish { throw Refusal() }
        #expect(try left() == ["Nordveil"], "Nothing to finish before the store is retired")
        try store.retire()
        #expect(throws: Refusal.self) { try store.finish { throw Refusal() } }
        #expect(store.exists, "The next launch has to know")
        try fill()
        try store.finish {}
        #expect(try left() == ["Nordveil"], "A new store is left alone")
    }
}
