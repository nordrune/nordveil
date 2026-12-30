// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

private func file(_ json: Data) throws -> MessageFile {
    let entry = try WireReply.decode(ItemReply.self, from: json).entry
    return try #require(entry?.message?.file)
}

private func transfers(_ who: String) -> [MessageFile] {
    Fixture.fileLines.filter { $0.who == who && $0.command == nil }.compactMap {
        guard case .updatedMessages(let entries) = ChatEvent(json: $0.json) else { return nil }
        return entries.first?.message?.file
    }
}

@Suite struct FileReplyTests {
    @Test func sentPhotoIsHereAtOnce() throws {
        let sent = try #require(
            WireReply.decode(ItemsReply.self, from: Fixture.file("/_send")).entries.first?.message)
        #expect(sent.attachment == .photo && sent.summary == "a photo")
        #expect(sent.preview?.starts(with: [0xFF, 0xD8]) == true)
        #expect(sent.file?.source?.filePath == "IMG_1.jpg" && sent.file?.transfer == .waiting)
    }

    @Test func noteFileHasNowhereToGo() throws {
        let note = try #require(
            WireReply.decode(ItemsReply.self, from: Fixture.file("/_create *1")).entries.first)
        #expect(note.message?.file?.transfer == .done)
    }

    @Test func downloadGoesFromOfferToDone() {
        let photo = transfers("B").filter { $0.id == 1 }
        #expect(photo.map(\.transfer) == [.offered, .moving(0), .moving(1), .done])
        #expect(photo.map { $0.source != nil } == [false, false, false, true])
    }

    @Test func uploadCanBeOpenedAllAlong() {
        let report = transfers("A").filter { $0.id == 2 }
        #expect(report.first?.progress == 1.0 / 3 && report.last?.transfer == .done)
        #expect(report.allSatisfy { $0.source != nil })
    }

    @Test func cancelledDownloadIsOfferedAgainWithoutAFile() throws {
        #expect(try file(Fixture.file("/freceive 2")).transfer == .waiting)
        let cancelled = try file(Fixture.file("/fcancel 2"))
        #expect(cancelled.transfer == .offered && cancelled.source == nil && cancelled.canReceive)
    }

    @Test func senderTakesAFileBack() throws {
        #expect(try file(Fixture.file("/fcancel 3")).transfer == .cancelled)
        #expect(transfers("B").last?.transfer == .cancelled)
        #expect(throws: ChatFailure.fileGone) {
            try WireReply.decode(ItemReply.self, from: Fixture.file("/freceive 3"))
        }
    }

    /// No line of the recording has this one, because all test servers are known to the core.
    @Test func unknownServersAreNamed() {
        let json = Data(
            #"{"error":{"error":{"errorType":{"fileNotApproved":{"fileId":1,"unknownServers":["xftp://key=@files.example:443"]}}}}}"#
                .utf8)
        #expect(throws: ChatFailure.unknownFileServers(["files.example"])) {
            try WireReply.decode(ItemReply.self, from: json)
        }
    }

    @Test func fileKeysAreNeverPrinted() throws {
        let photo = try file(Fixture.file("/_update item *1"))
        let key = try #require(photo.source?.cryptoArgs?.fileKey)
        #expect(!"\(photo) \(String(reflecting: photo.source))".contains(key))
    }

    @Test func lateReplyDoesNotUndoAFinishedDownload() {
        let late = attachment(1, .photo, .waiting)
        #expect(late.replacing(attachment(1)).file?.transfer == .done)
        #expect(late.replacing(attachment(1, .photo, .moving(0.5))).file?.transfer == .moving(0.5))
        var again = attachment(1, .photo, .offered)
        #expect(again.replacing(late).file?.transfer == .waiting)
        #expect(again.replacing(attachment(1, .photo, .moving(0.5))).file?.transfer == .moving(0.5))
        again.file?.isOfferedAgain = true
        #expect(again.replacing(late).file?.transfer == .offered)
        #expect(again.replacing(attachment(1, .photo, .moving(0.5))).file?.transfer == .offered)
    }
}

@Suite struct FileNameTests {
    @Test(arguments: [
        ("report.pdf", "report.pdf"), ("../../etc/passwd", "passwd"), ("a\\b:c.txt", "c.txt"),
        ("..", "file"), ("", "file"), (" .hidden", "hidden"), ("a\u{0}b\n.txt", "ab.txt"),
    ])
    func isAlwaysOnePlainName(name: String, safe: String) { #expect(FileName.safe(name) == safe) }

    @Test func longNameKeepsItsKind() {
        let name = FileName.safe(String(repeating: "ü", count: 300) + ".pdf")
        #expect(name.hasSuffix(".pdf") && name.utf8.count < 200)
    }

    @Test(arguments: [
        ("a.PDF", true), ("voice.m4a", true), ("page.html", false), ("logo.svg", false),
        ("letter.docx", false), ("list.m3u8", false), ("noextension", false), ("a.pdf.html", false),
    ])
    func onlyInertKindsArePreviewed(name: String, isSafe: Bool) {
        #expect(FileName.hasSafePreview(name) == isSafe)
    }

    @Test func takenNamesAreNumbered() {
        let taken: Set = ["a.tar.gz", "a.tar_1.gz", "plain"]
        #expect(FileName.unique("a.tar.gz", isTaken: taken.contains) == "a.tar_2.gz")
        #expect(FileName.unique("plain", isTaken: taken.contains) == "plain_1")
        #expect(FileName.unique("new", isTaken: taken.contains) == "new")
    }

    @Test func ownNamesAreRandomAndTellNoTime() throws {
        #expect(FileName.photo(isPNG: true, token: "0a") == "IMG_0a.png")
        let names = (0..<500).flatMap { _ in
            [FileName.photo(isPNG: false), FileName.voice(), FileName.video()]
        }
        #expect(Set(names).count == names.count)
        #expect(
            names.allSatisfy {
                $0.wholeMatch(
                    of: /IMG_[0-9a-f]{12}\.jpg|voice_[0-9a-f]{12}\.m4a|video_[0-9a-f]{12}\.mp4/)
                    != nil
            })
        let digits = Set(names.flatMap { $0.split(separator: ".")[0].suffix(12) })
        #expect(digits.count == 16, "Not only the ones a date has")
    }

    @Test func tokenComesFromItsGenerator() {
        struct Same: RandomNumberGenerator { func next() -> UInt64 { 0 } }
        var same = Same()
        #expect(FileName.token(using: &same) == "000000000000")
    }

    @Test(arguments: [
        ("trip.HEIC", ImageFormat.jpeg, "trip.jpg"), ("scan.v2.tiff", .png, "scan.v2.png"),
        ("a.JPEG", .jpeg, "a.JPEG"), ("a.jpg", .png, "a.png"), ("a.png", .png, "a.png"),
        ("notes v1.2", .jpeg, "notes v1.2.jpg"), ("plain", .png, "plain.png"),
        ("../x/y.heif", .jpeg, "y.jpg"),
    ])
    func rewrittenImageKeepsItsStem(name: String, format: ImageFormat, expected: String) {
        #expect(FileName.image(name, as: format) == expected)
    }

    @Test func stagedPhotoGetsItsKindFromTheCore() async throws {
        let photo = try await ChatClient(link: ScriptedLink()).stagePhoto(Data([1]))
        #expect(photo.name.hasSuffix(".png") && photo.size == Int64(ScriptedLink.png.count))
        #expect(photo.preview != nil)
    }
}

@Suite struct TemporaryExportTests {
    private let root = URL.temporaryDirectory.appending(path: "exports-\(UUID().uuidString)")
    private var exists: Bool { FileManager.default.fileExists(atPath: root.path()) }

    @Test func eachCopyIsRemovedAlone() async throws {
        let exports = TemporaryExports(root: root, protection: nil)
        let first = try await exports.make(name: "a/b.txt") { try Data("1".utf8).write(to: $0) }
        let second = try await exports.make(name: "b.txt") { try Data("2".utf8).write(to: $0) }
        #expect(first.lastPathComponent == "b.txt" && first != second)
        await exports.remove(first)
        #expect(throws: (any Error).self) { try Data(contentsOf: first) }
        #expect(try Data(contentsOf: second) == Data("2".utf8))
        await exports.removeAll()
        #expect(!exists)
    }

    @Test func removingAllCatchesTheOneInProgress() async throws {
        let exports = TemporaryExports(root: root, protection: nil)
        let hold = Hold()
        let export = Task {
            try await exports.make(name: "late.txt") { file in
                await hold.pass()
                // Like a decryption that had the file open already.
                try FileManager.default.createDirectory(
                    at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("secret".utf8).write(to: file)
            }
        }
        await hold.reached()
        await exports.removeAll()
        hold.release()
        await #expect(throws: CancellationError.self) { try await export.value }
        let left = (try? FileManager.default.contentsOfDirectory(atPath: root.path())) ?? []
        #expect(left.isEmpty)
        try? FileManager.default.removeItem(at: root)
    }

    @Test func failedCopyLeavesNothing() async {
        let exports = TemporaryExports(root: root, protection: nil)
        await #expect(throws: ChatFailure.fileGone) {
            try await exports.make(name: "a") { _ in throw ChatFailure.fileGone }
        }
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: root.path())) ?? []).isEmpty)
        try? FileManager.default.removeItem(at: root)
    }
}
