// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Synchronization
import Testing

@testable import GlassCore

private let text = PasteType(
    "public.utf8-plain-text", supertypes: ["public.plain-text", "public.text", "public.data"],
    extensions: ["txt"])
private let rtf = PasteType(
    "public.rtf", supertypes: ["public.text", "public.data"], extensions: ["rtf"])
private let web = PasteType("public.url", supertypes: ["public.data"])
private let link = PasteType("public.file-url", supertypes: ["public.url", "public.data"])
private let icon = PasteType(
    "com.apple.icns", supertypes: ["public.image", "public.data"], extensions: ["icns"])
private let anyImage = PasteType("public.image", supertypes: ["public.data"])
private let archive = PasteType(
    "com.apple.webarchive", supertypes: ["public.data"], extensions: ["webarchive"])
private let unknown = PasteType("com.example.private")
private let raw = PasteType("public.data", supertypes: ["public.item"])

private func image(_ identifier: String, _ kind: String) -> PasteType {
    PasteType(identifier, supertypes: ["public.image", "public.data"], extensions: [kind])
}
private let png = image("public.png", "png")
private let heic = image("public.heic", "heic")
private let gif = image("com.compuserve.gif", "gif")

private let movie = PasteType(
    "com.apple.quicktime-movie",
    supertypes: ["public.movie", "public.audiovisual-content", "public.data"],
    extensions: ["mov", "qt"])
private let sound = PasteType(
    "public.mp3", supertypes: ["public.audio", "public.audiovisual-content", "public.data"],
    extensions: ["mp3"])
private let pdf = PasteType("com.adobe.pdf", supertypes: ["public.data"], extensions: ["pdf"])
private let zip = PasteType(
    "public.zip-archive", supertypes: ["public.archive", "public.data"], extensions: ["zip"])
private let json = PasteType(
    "public.json", supertypes: ["public.text", "public.data"], extensions: ["json"])

@Suite struct PasteRuleTests {
    private func source(_ items: [PasteType]...) -> PasteSource? {
        guard case .attachment(let source) = PasteRule.choice(items, canAttach: true) else {
            return nil
        }
        return source
    }

    @Test(arguments: [[text], [web], [text, web], [text, rtf], [text, archive], [text, json]])
    func textStaysText(item: [PasteType]) {
        #expect(PasteRule.choice([item], canAttach: true) == .text)
        #expect(PasteRule.choice([item], canAttach: false) == .text)
    }

    @Test(arguments: [[], [unknown]])
    func nothingToPaste(item: [PasteType]) {
        #expect(PasteRule.choice([item], canAttach: true) == nil)
        #expect(PasteRule.choice([], canAttach: true) == nil)
    }

    @Test(arguments: [
        ([png], PasteSource.Kind.image, png), ([web, png], .image, png),
        ([text, web, heic, png], .image, heic), ([anyImage], .image, anyImage),
        ([anyImage, png], .image, png), ([png, gif], .image, gif),
        ([movie], .video, movie), ([text, movie], .video, movie), ([movie, heic], .image, heic),
        ([pdf], .file, pdf), ([text, pdf], .file, pdf), ([web, sound], .file, sound),
        ([text, zip], .file, zip), ([json], .file, json), ([rtf], .file, rtf),
        ([raw], .file, raw), ([raw, zip], .file, zip), ([unknown, archive], .file, archive),
    ])
    func attachmentBeatsItsTitle(item: [PasteType], kind: PasteSource.Kind, type: PasteType) {
        #expect(
            source(item) == PasteSource(kind: kind, item: 0, type: type, isFile: false))
    }

    @Test(arguments: [
        ([link], PasteSource.Kind.link, link), ([link, text], .link, link),
        ([link, icon, text], .link, link), ([link, raw], .link, link),
        ([link, pdf], .file, pdf), ([json, link], .file, json), ([rtf, text, link], .file, rtf),
        ([png, link, text], .image, png), ([movie, link], .video, movie),
        ([link, png, gif], .image, gif),
    ])
    func copiedFileIsNeverItsNameOrIcon(
        item: [PasteType], kind: PasteSource.Kind, type: PasteType
    ) {
        #expect(source(item) == PasteSource(kind: kind, item: 0, type: type, isFile: true))
        #expect(PasteRule.choice([item], canAttach: false) == nil, "Nor is its path a text")
    }

    /// A spreadsheet adds a picture of the copied cells.
    @Test func pictureOfRichTextIsNotMeant() {
        #expect(source([text, rtf, png, pdf]) == nil)
        #expect(source([rtf, png])?.type == png)
    }

    @Test func firstAttachmentOfSeveralItemsWins() {
        #expect(source([text], [pdf], [png])?.item == 1)
        #expect(source([text], [web]) == nil)
        #expect(PasteRule.choice([[png], [text]], canAttach: false) == .text)
        #expect(PasteRule.choice([[png], [movie, pdf]], canAttach: false) == nil)
    }

    @Test func kindFollowsTheType() {
        #expect(PasteRule.kind(of: icon) == .image)
        #expect(PasteRule.kind(of: movie) == .video)
        #expect(PasteRule.kind(of: sound) == .file)
        #expect(PasteRule.kind(of: PasteType("")) == .file)
    }

    @Test(arguments: [
        ("report", pdf, "report.pdf"), ("report.PDF", pdf, "report.PDF"),
        ("report.v2", pdf, "report.v2.pdf"), ("clip.qt", movie, "clip.qt"),
        ("../../etc/passwd", raw, "passwd"), ("notes.xyz", raw, "notes.xyz"),
        (nil, pdf, "file.pdf"), ("", gif, "file.gif"), (" .. ", raw, "file"),
        ("a", PasteType("x", extensions: ["../b", "", "TXT"]), "a.txt"),
        ("a", PasteType("x", extensions: ["a b"]), "a"),
    ])
    func nameIsPlainAndFitsTheType(suggested: String?, type: PasteType, name: String) {
        #expect(PasteRule.fileName(suggested, type: type) == name)
    }

    @Test(arguments: [
        ("file:///var/mobile/Shared/a.pdf", true),
        ("file:///var/mobile/Data/ME/tmp/export/a.pdf", false),
        ("file:///private/var/mobile/Data/ME/tmp/a.pdf", false),
        ("file:///var/mobile/Shared/../Data/ME/a.pdf", false),
        ("file:///var/mobile/Data/MEAT/a.pdf", true),
        ("file:///var/mobile/Group/OURS/core/chat_chat.db", false),
        ("file:///private/var/mobile/Group/OURS/core/a.pdf", false),
        ("file:///var/mobile/Group/THEIRS/a.pdf", true), ("https://example.com/a.pdf", false),
    ])
    func ownFilesAreNotRead(link: String, isForeign: Bool) throws {
        let own = ["/var/mobile/Data/ME", "/var/mobile/Group/OURS"].map {
            URL(filePath: $0, directoryHint: .isDirectory)
        }
        #expect(PasteRule.isForeign(try #require(URL(string: link)), own: own) == isForeign)
    }

    /// The system follows a link before it goes up, so `..` can lead from a shared folder into ours.
    @Test func ownFileBehindALinkIsNotRead() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let own = root.appending(path: "own")
        let shared = root.appending(path: "shared")
        for folder in [own.appending(path: "core"), shared] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        for folder in [own, shared] {
            try Data([1]).write(to: folder.appending(path: "chat_chat.db"))
        }
        try FileManager.default.createSymbolicLink(
            at: shared.appending(path: "link"), withDestinationURL: own.appending(path: "core"))
        let link = URL(filePath: shared.path + "/link/../chat_chat.db")
        #expect(!PasteRule.isForeign(link, own: [own]))
        #expect(PasteRule.isForeign(shared.appending(path: "chat_chat.db"), own: [own]))
    }

    enum GivenUp: CaseIterable { case beforeStarting, whileStarting, whileLoading }

    @MainActor
    @Test(arguments: GivenUp.allCases)
    func givenUpLoadStopsAndCopiesNothing(when: GivenUp) async {
        let progress = Progress(totalUnitCount: 1)
        let copies = Mutex(0)
        let started = Mutex<PasteLoad<Void>?>(nil)
        let reading = Task { @MainActor in
            if when == .beforeStarting { withUnsafeCurrentTask { $0?.cancel() } }
            try await PasteLoad<Void>.value { load in
                started.withLock { $0 = load }
                switch when {
                case .beforeStarting: load.answer { copies.withLock { $0 += 1 } }
                case .whileStarting: withUnsafeCurrentTask { $0?.cancel() }
                case .whileLoading: break
                }
                return progress
            }
        }
        while when != .beforeStarting, started.withLock({ $0 == nil }) { await Task.yield() }
        reading.cancel()
        started.withLock(\.self)?.answer { copies.withLock { $0 += 1 } }
        await #expect(throws: CancellationError.self) { try await reading.value }
        #expect(copies.withLock(\.self) == 0)
        #expect(progress.isCancelled == (when != .beforeStarting), "Never started when too late")
    }

    @Test func secondAnswerIsIgnored() async throws {
        let value = try await PasteLoad.value { load in
            load.answer { 1 }
            load.answer { 2 }
            return Progress(totalUnitCount: 1)
        }
        #expect(value == 1)
    }
}

@MainActor
@Suite struct PasteModelTests {
    private let backend = FakeBackend()
    private let file = URL(filePath: "/tmp/capture/1/a.gif")
    private let removal = FakeBackend.Call.change("remove capture a.gif")

    private func opened(sendsFiles: Bool = true) async -> ShellModel {
        var chat = conversation(1)
        chat.canSendFiles = sendsFiles
        await backend.set(conversations: [chat, conversation(2)])
        let model = ShellModel(backend: backend, images: FakeImages())
        await model.send(.phase(.active, at: .now))?.value
        model.select("@1")
        return model
    }

    private func paste(
        _ content: PastedContent, as kind: Message.Attachment = .photo, into model: ShellModel
    ) async {
        await model.attachPaste(kind, Task { content }) { _, _ in
            VideoClip(frame: Data([1]), seconds: 3)
        }
    }

    @Test func photoGoesLikeAPickedOne() async {
        let model = await opened()
        #expect(model.canAttach)
        await paste(.photo(Data([1])), into: model)
        #expect(model.attachment?.name == "IMG.jpg" && model.canChooseSize)
        await model.setFullSize(true)?.value
        #expect(model.attachment?.name == "HD.jpg")
    }

    @Test func animationGoesAsAFileAndItsCopyIsDeleted() async {
        let model = await opened()
        await paste(.file(file), into: model)
        #expect(model.attachment?.name == "a.gif" && !model.canChooseSize)
        #expect(await backend.stagedURLs == [file])
        #expect(await backend.calls.contains(removal))
    }

    @Test func videoIsConvertedAndItsOriginalDeleted() async {
        let model = await opened()
        await paste(.video(file), as: .video(seconds: 0), into: model)
        #expect(model.attachment?.name == "video_1.mp4")
        #expect(await backend.calls.contains(removal))
    }

    @Test func failureDeletesTheCopy() async {
        let model = await opened()
        await model.attachPaste(.video(seconds: 0), Task { [file] in .video(file) }) { _, _ in
            throw ChatFailure.unreadableFile
        }
        #expect(model.attachment == nil && model.alert != nil && model.canAttach)
        #expect(await backend.calls.contains(removal))
        #expect(await backend.calls.contains(.change("remove capture video.mp4")))
    }

    @Test func unreadableClipboardIsReported() async {
        let model = await opened()
        await model.attachPaste(.photo, Task { throw ChatFailure.unreadableFile }) { _, _ in
            VideoClip(frame: Data(), seconds: 0)
        }
        #expect(model.attachment == nil && model.alert?.title == "Could not attach this")
    }

    enum Guard: CaseIterable { case editing, noFiles, recording, full, noChat }

    @Test(arguments: Guard.allCases)
    func refusedPasteLeavesNoCopy(reason: Guard) async {
        let model = await opened(sendsFiles: reason != .noFiles)
        let photo = MediaPick.photo { Data([1]) }
        switch reason {
        case .editing: model.editTarget = attachment(5, outgoing: true)
        case .noFiles: break
        case .recording: model.recording = .starting
        case .full:
            await model.attach(Array(repeating: photo, count: MediaSelection.limit)).value
        case .noChat: model.select(nil)
        }
        #expect(!model.canAttach)
        await paste(.file(file), into: model)
        #expect(await backend.calls.contains(removal))
        #expect(await backend.stagedURLs.isEmpty)
        #expect((model.editTarget != nil) == (reason == .editing))
        #expect((model.recording != nil) == (reason == .recording))
        #expect(model.attachments.count == (reason == .full ? MediaSelection.limit : 0))
        #expect(!model.isStaging)
    }

    enum Exit: CaseIterable { case discard, otherChat, purge }

    /// A large item from another device can still be on its way.
    @Test(arguments: Exit.allCases)
    func givenUpWhileReadingLeavesNoCopy(exit: Exit) async {
        let model = await opened()
        let hold = Hold()
        let reading = Task<PastedContent, any Error> { [file] in
            await hold.pass()
            return .file(file)
        }
        let paste = Task {
            await model.attachPaste(.photo, reading) { _, _ in throw ChatFailure.unreadableFile }
        }
        await hold.reached()
        #expect(await model.settle { model.isStaging })
        switch exit {
        case .discard: model.discardAttachment()
        case .otherChat: model.select("@2")
        case .purge: model.send(.phase(.background, at: .now))
        }
        #expect(!model.isStaging)
        hold.release()
        await paste.value
        #expect(reading.isCancelled && model.attachment == nil && model.alert == nil)
        #expect(await backend.logged(removal))
        #expect(await backend.stagedURLs.isEmpty)
    }

    /// `isSent` leaves with the choice at the time of the submit, and the composer has the next one.
    @Test(arguments: [false, true])
    func longReadTakesTheSizeOfItsMessage(isSent: Bool) async {
        let model = await opened()
        await model.attachPhoto { Data([1]) }
        if isSent { await model.setFullSize(true)?.value }
        let hold = Hold()
        let reading = Task<PastedContent, any Error> {
            await hold.pass()
            return .photo(Data([1]))
        }
        let paste = Task {
            await model.attachPaste(.photo, reading) { _, _ in throw ChatFailure.unreadableFile }
        }
        await hold.reached()
        #expect(await model.settle { model.attachments.count == 2 })
        if isSent { model.submit("") } else { await model.setFullSize(true)?.value }
        hold.release()
        await paste.value
        if isSent {
            await model.drainOutgoing()
            #expect(await backend.sentFiles == ["HD.jpg", "HD.jpg"])
        } else {
            #expect(model.attachments.compactMap(\.file?.name) == ["HD.jpg", "HD.jpg"])
            #expect(model.isFullSize)
        }
    }

    @Test func messageSentWhileReadingTakesItAlong() async {
        let model = await opened()
        let hold = Hold()
        let reading = Task<PastedContent, any Error> {
            await hold.pass()
            return .photo(Data([1]))
        }
        let paste = Task {
            await model.attachPaste(.photo, reading) { _, _ in throw ChatFailure.unreadableFile }
        }
        await hold.reached()
        #expect(await model.settle { model.isStaging })
        #expect(model.submit("look") != nil)
        hold.release()
        await paste.value
        await model.drainOutgoing()
        #expect(await backend.sentFiles == ["IMG.jpg"])
        #expect(!model.canChooseSize && model.attachment == nil)
    }
}

/// Reads the way `PhotoLibrary` does: beside state that must not leave its actor.
private actor Shelf {
    private final class Box { var starts = 0 }
    private let box = Box()
    var starts: Int { box.starts }

    func load(_ answer: Int?) async throws -> Int {
        try await PasteLoad.value { load in
            box.starts += 1
            if let answer { load.answer { answer } }
            return Progress(totalUnitCount: 1)
        }
    }
}

@Suite struct ActorLoadTests {
    @Test func loadStaysInTheActorAndEndsWhenGivenUp() async throws {
        let shelf = Shelf()
        #expect(try await shelf.load(7) == 7)
        let endless = Task { try await shelf.load(nil) }
        while await shelf.starts < 2 { await Task.yield() }
        endless.cancel()
        await #expect(throws: CancellationError.self) { try await endless.value }
    }
}

@Suite struct ChunkWriterTests {
    private func emptyFile() throws -> URL {
        let file = URL.temporaryDirectory.appending(path: "chunks-\(UUID().uuidString)")
        try Data().write(to: file)
        return file
    }

    @Test func piecesArriveInOrderAndLateOnesAreIgnored() throws {
        let file = try emptyFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let writer = try ChunkWriter(to: file)
        #expect(writer.append(Data([1, 2])) && writer.append(Data([3])))
        try writer.finish()
        #expect(!writer.append(Data([4])))
        writer.close()
        #expect(try Data(contentsOf: file) == Data([1, 2, 3]))
    }

    @Test func fileHasToBeThere() {
        #expect(throws: (any Error).self) {
            try ChunkWriter(to: URL(filePath: "/tmp/none/\(UUID().uuidString)"))
        }
    }

    #if os(Linux)
        @Test func fullDiskIsReportedAtTheEnd() throws {
            let writer = try ChunkWriter(to: URL(filePath: "/dev/full"))
            #expect(!writer.append(Data([1])))
            #expect(throws: (any Error).self) { try writer.finish() }
            writer.close()
            #expect(throws: (any Error).self) { try writer.finish() }
        }
    #endif
}
