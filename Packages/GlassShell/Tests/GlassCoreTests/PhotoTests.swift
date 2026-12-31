// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Synchronization
import Testing

@testable import GlassCore

private let now = ContinuousClock.now
private let removal = FakeBackend.Call.change("remove capture image")

@MainActor
private func opened(_ backend: FakeBackend, _ images: FakeImages = FakeImages()) async -> ShellModel
{
    await backend.set(conversations: [conversation(1), conversation(2)])
    let model = ShellModel(backend: backend, images: images)
    await model.send(.phase(.active, at: now))?.value
    model.select("@1")
    return model
}

@Suite struct ImageRuleTests {
    @Test(arguments: [
        ("public.heic", 1, true), ("public.png", 1, true), ("com.compuserve.gif", 1, true),
        ("com.compuserve.gif", 12, false), ("public.png", 8, false),
        ("org.webmproject.webp", 2, false),
        ("com.adobe.pdf", 1, false), ("public.svg-image", 1, false),
        ("public.jpeg", 2, true), ("public.heic", 0, true),
    ])
    func onlyStillPicturesAreCleaned(type: String, frames: Int, isCleaned: Bool) {
        #expect(ImageRule.needsCleaning(type: type, frames: frames) == isCleaned)
    }

    @Test(arguments: [
        ("public.heic", 1, 0, true), ("public.heic", 1, 1, false),
        ("public.jpeg", 1, 1, false), ("com.compuserve.gif", 12, 0, false),
    ])
    func onlyWhatFitsIntoMemoryIsAPhoto(type: String, frames: Int, excess: Int64, isPhoto: Bool) {
        let bytes = MessageFile.photoLimit + excess
        #expect(ImageRule.isPhoto(type: type, frames: frames, bytes: bytes) == isPhoto)
    }

    @Test func fileKeepsItsKindAndTransparency() {
        #expect(ImageRule.fileAttempt(isPNG: false, hasAlpha: false) == .jpeg(0.9, 8_192))
        #expect(ImageRule.fileAttempt(isPNG: true, hasAlpha: false) == .png(8_192))
        #expect(ImageRule.fileAttempt(isPNG: false, hasAlpha: true) == .png(8_192))
    }

    @Test func photoGetsWorseOnlyWhenItHasTo() {
        let photo = ImageRule.photoAttempts(isPNG: false, hasAlpha: false)
        #expect(photo.first == .jpeg(0.84, 4_096) && photo.allSatisfy { $0.pixels == 4_096 })
        #expect(photo.compactMap(\.quality) == photo.compactMap(\.quality).sorted(by: >))
        let opaque = ImageRule.photoAttempts(isPNG: true, hasAlpha: false)
        #expect(opaque.first == .png(4_096) && Array(opaque.dropFirst()) == photo)
        let clear = ImageRule.photoAttempts(isPNG: true, hasAlpha: true)
        #expect(clear.allSatisfy { $0.format == .png }, "Full size never gives up transparency")
        let last = clear.last?.pixels ?? .max
        #expect(last * last * 4 < ImageRule.photoBytes, "Fits even without compression")
        #expect(ImageRule.photoBytes < Int(MessageFile.photoLimit))
    }

    /// The file servers take 262,144 bytes at a time. The core adds the length, the seal, and a
    /// header with the name.
    @Test func standardPhotoFillsOneChunk() {
        let name = FileName.photo(isPNG: false).utf8.count
        let framed = ImageRule.standardBytes + 8 + 16 + (1 + name + 1)
        #expect(framed <= 262_144 && framed > 262_144 * 3 / 4, "Less would go in chunks of 64 KiB")
    }

    @Test func cameraPhotoLosesPixelsBeforeItLooksBad() {
        let photo = ImageRule.standardAttempts(isPNG: false, hasAlpha: false, bytes: 3_000_000)
        #expect(photo.first == .jpeg(0.9, 2_048) && photo.allSatisfy { $0.format == .jpeg })
        #expect(photo.map(\.pixels) == photo.map(\.pixels).sorted(by: >))
        #expect(photo.allSatisfy { $0.quality! >= 0.66 || $0.pixels <= 1_024 })
        for (first, next) in zip(photo, photo.dropFirst()) where first.pixels == next.pixels {
            #expect(first.quality! > next.quality!)
        }
        let last = photo.last?.pixels ?? .max
        #expect(last * last / 2 < ImageRule.standardBytes, "Even noise, at 4 bits for a pixel")
    }

    @Test func screenshotKeepsItsSizeWhenItFits() {
        let small = ImageRule.standardAttempts(isPNG: true, hasAlpha: false, bytes: 200_000)
        #expect(small.first == .png(4_096), "Nothing is lost")
        let large = ImageRule.standardAttempts(isPNG: true, hasAlpha: false, bytes: 3_000_000)
        #expect(large.first == .jpeg(0.9, 4_096) && Array(small.dropFirst()) == large)
        let jpeg = ImageRule.standardAttempts(isPNG: false, hasAlpha: false, bytes: 200_000)
        #expect(jpeg == large, "A small JPEG is no camera photo either")
        let photo = ImageRule.standardAttempts(isPNG: false, hasAlpha: false, bytes: 3_000_000)
        #expect(Array(large.suffix(photo.count)) == photo)
    }

    /// Stands in for an encoder: more pixels and more quality take more bytes.
    @Test(arguments: [2_000, 40_000, 90_000, 150_000, 400_000, 1_200_000])
    func searchFindsTheSameAsTryingAll(detail: Double) throws {
        let attempts = ImageRule.standardAttempts(isPNG: true, hasAlpha: false, bytes: 100_000)
        var calls = 0
        func make(_ attempt: ImageRule.Attempt) -> ImageRule.Attempt? {
            calls += 1
            let part = pow(Double(attempt.pixels) / 2_048, 2) * pow(attempt.quality ?? 3, 3)
            return part * detail * 4 <= Double(ImageRule.standardBytes) ? attempt : nil
        }
        let first = try #require(attempts.first { make($0) != nil })
        let tried = calls
        calls = 0
        #expect(ImageRule.firstFit(attempts, make) == first)
        #expect(calls <= min(tried + 1, 25))
        #expect(ImageRule.firstFit(attempts) { _ in Int?.none } == nil)
        #expect(ImageRule.firstFit([]) { _ in 1 } == nil)
    }

    @Test func boundedDeduplicatesClampedSizes() {
        let attempts = ImageRule.standardAttempts(isPNG: true, hasAlpha: false, bytes: 100_000)
        let bounded = ImageRule.bounded(attempts, to: 1_200)
        #expect(bounded.allSatisfy { $0.pixels <= 1_200 })
        #expect(Set(bounded).count == bounded.count)
        let jpeg1200 = bounded.filter { $0.format == .jpeg && $0.pixels == 1_200 }
        #expect(jpeg1200.count == 13)
    }

    @Test(arguments: [100_000, 3_000_000])
    func transparencyGoesBeforeTheTextDoes(bytes: Int) throws {
        let all = ImageRule.standardAttempts(isPNG: true, hasAlpha: true, bytes: bytes)
        let clear = all.prefix { $0.format == .png }
        #expect(clear.map(\.pixels) == (bytes < 200_000 ? [4_096] : []) + [2_048])
        let opaque = ImageRule.standardAttempts(isPNG: true, hasAlpha: false, bytes: bytes)
            .drop { $0.format == .png }
        #expect(
            Array(all.dropFirst(clear.count)) == Array(opaque),
            "Then it keeps the screenshot ladder"
        )
        let last = try #require(all.last)
        #expect(last.format == .jpeg)
        #expect(last.pixels * last.pixels / 2 < ImageRule.standardBytes, "Even noise")
    }

    /// `fitting` is the longest side at which a PNG of the picture is small enough.
    @Test(arguments: [
        (4_096, ImageRule.Attempt.png(4_096)), (2_048, .png(2_048)),
        (2_047, .jpeg(0.9, 4_096)), (240, .jpeg(0.9, 4_096)),
    ])
    func clearPictureStaysAPNGOnlyWhileItCanBeRead(fitting: Int, best: ImageRule.Attempt) {
        let attempts = ImageRule.standardAttempts(isPNG: true, hasAlpha: true, bytes: 400_000)
        let found = ImageRule.firstFit(attempts) { attempt in
            attempt.format == .jpeg || attempt.pixels <= fitting ? attempt : nil
        }
        #expect(found == best)
    }

    /// A sticker has fewer pixels than the first sizes, and keeps all of them either way.
    @Test func smallClearPictureKeepsItsSize() {
        let attempts = ImageRule.bounded(
            ImageRule.standardAttempts(isPNG: true, hasAlpha: true, bytes: 100_000), to: 500)
        #expect(attempts.first == .png(500) && attempts.dropFirst().first == .jpeg(0.9, 500))
        #expect(attempts.allSatisfy { $0.pixels == 500 })
    }
}

@MainActor
@Suite struct ImageFileTests {
    let backend = FakeBackend()

    @Test func imageGoesOutAsItsCleanCopy() async {
        let model = await opened(backend, FakeImages(file: { _ in .jpeg }))
        await model.attachFile(at: URL(filePath: "/tmp/trip.heic"))
        #expect(model.attachment?.name == "trip.jpg" && !model.canChooseSize)
        #expect(await backend.stagedURLs.map(\.path) == ["/tmp/capture/image"])
        #expect(await backend.calls.last == removal)
    }

    @Test func otherFileStaysAsItIs() async {
        let model = await opened(backend)
        await model.attachFile(at: URL(filePath: "/tmp/a.pdf"))
        #expect(model.attachment?.name == "a.pdf")
        #expect(await backend.stagedURLs.map(\.path) == ["/tmp/a.pdf"])
        #expect(await backend.calls.contains(removal))
    }

    /// It could hold a place, so it is not sent as it is.
    @Test func unreadableImageIsNotSent() async {
        let model = await opened(
            backend, FakeImages(file: { _ in throw ChatFailure.unreadableFile }))
        await model.attachFile(at: URL(filePath: "/tmp/trip.heic"))
        #expect(model.attachment == nil && model.alert != nil && !model.isStaging)
        #expect(await backend.stagedURLs.isEmpty)
        #expect(await backend.calls.contains(removal))
    }

    @Test func copyIsDeletedWhenItCannotBeEncrypted() async {
        let model = await opened(backend, FakeImages(file: { _ in .png }))
        await backend.fail(.attach, with: .fileTooLarge)
        await model.attachFile(at: URL(filePath: "/tmp/scan.png"))
        #expect(model.attachment == nil && model.alert != nil)
        #expect(await backend.calls.contains(removal))
    }
}

@MainActor
@Suite struct FullSizeTests {
    let backend = FakeBackend()

    @Test func switchingReadsOnceAndLeavesNoOldFile() async {
        let model = await opened(backend)
        let reads = Mutex(0)
        await model.attachPhoto {
            reads.withLock { $0 += 1 }
            return Data([1])
        }
        #expect(model.canChooseSize && !model.isFullSize && model.attachment?.name == "IMG.jpg")
        let toFull = model.setFullSize(true)
        #expect(model.isStaging && model.attachment == nil && model.isFullSize)
        #expect(model.setFullSize(true) == nil, "Nothing to change")
        await toFull?.value
        #expect(model.attachment?.name == "HD.jpg")
        #expect(await backend.logged(.discard("IMG.jpg")))
        await model.setFullSize(false)?.value
        #expect(model.attachment?.name == "IMG.jpg")
        #expect(await backend.logged(.discard("HD.jpg")))
        #expect(reads.withLock { $0 } == 1)
        #expect(await model.send(""))
        #expect(await backend.sentFiles == ["IMG.jpg"])
    }

    @Test func switchingWhilePreparingGivesUpTheFirst() async {
        let model = await opened(backend)
        let hold = await backend.hold(.attach)
        let attach = Task { await model.attachPhoto { Data([1]) } }
        await hold.reached()
        await model.setFullSize(true)?.value
        #expect(model.attachment?.name == "HD.jpg")
        hold.release()
        await attach.value
        #expect(model.attachment?.name == "HD.jpg" && model.alert == nil)
        #expect(await backend.logged(.discard("IMG.jpg")))
    }

    @Test func sendRightAfterSwitchingSendsTheNewSize() async {
        let model = await opened(backend)
        await model.attachPhoto { Data([1]) }
        let hold = await backend.hold(.change("full size"))
        let change = model.setFullSize(true)
        #expect(model.submit("look") != nil)
        #expect(!model.isStaging && !model.canChooseSize && !model.isFullSize)
        await hold.reached()
        #expect(await backend.sentFiles.isEmpty)
        model.send(.phase(.background, at: now))
        hold.release()
        await change?.value
        await model.drainOutgoing()
        #expect(await backend.sentFiles == ["HD.jpg"], "Also when the app was left")
        #expect(await backend.logged(.discard("IMG.jpg")))
        #expect(await !backend.calls.contains(.discard("HD.jpg")))
        #expect(model.outgoing.isEmpty)
    }

    @Test(arguments: [true, false])
    func purgeKeepsOnlyAPhotoThatIsReady(isReady: Bool) async {
        let model = await opened(backend)
        await model.attachPhoto { Data([1]) }
        let hold = await backend.hold(.change("full size"))
        let change = model.setFullSize(true)
        await hold.reached()
        if isReady {
            hold.release()
            await change?.value
            #expect(model.attachment?.name == "HD.jpg")
        }
        model.send(.phase(.background, at: now))
        #expect(!model.canChooseSize && !model.isFullSize && !model.isStaging)
        hold.release()
        await change?.value
        #expect(model.attachment == nil && model.alert == nil)
        if !isReady { #expect(await backend.logged(.discard("HD.jpg"))) }
        await model.send(.phase(.active, at: now))?.value
        #expect(model.attachment?.name == (isReady ? "HD.jpg" : nil))
        #expect(!model.canChooseSize, "The original did not wait")
    }

    @Test func nextPhotoStartsSmallAgain() async {
        let model = await opened(backend)
        await model.attachPhoto { Data([1]) }
        await model.setFullSize(true)?.value
        #expect(await model.send(""))
        await model.attachPhoto { Data([2]) }
        #expect(!model.isFullSize && model.attachment?.name == "IMG.jpg")
        model.discardAttachment()
        #expect(!model.canChooseSize && model.setFullSize(true) == nil)
    }

    /// The camera keeps no other copy of the photo.
    @Test func failedFullSizeGoesBackToSmall() async {
        let model = await opened(
            backend, FakeImages(photo: { throw ChatFailure.unreadableFile }))
        await model.attachPhoto { Data([1]) }
        await model.setFullSize(true)?.value
        #expect(model.alert?.title == "Could not attach this" && !model.isFullSize)
        #expect(await model.settle { model.attachment != nil })
        #expect(model.attachment?.name == "IMG.jpg" && model.canChooseSize)
    }

    @Test func photoKeepsItsBytesAndGetsAPreview() async throws {
        let link = ScriptedLink()
        let client = ChatClient(link: link)
        let bytes = Data(count: 3_000_000)
        let staged = try await client.stagePhoto(CleanImage(data: bytes, format: .png))
        #expect(staged.size == 3_000_000 && staged.preview != nil)
        #expect(staged.name.hasPrefix("IMG_") && staged.name.hasSuffix(".png"))
        #expect(await link.sent == ["store 3000000"])
        let command = WireCommand.send(.contact(1), text: "", quoting: nil, file: staged).text
        #expect(command.contains(#""type":"image""#) && command.contains(staged.name))
        let large = CleanImage(
            data: Data(count: Int(MessageFile.photoLimit) + 1), format: .jpeg)
        await #expect(throws: ChatFailure.fileTooLarge) { try await client.stagePhoto(large) }
        #expect(await link.sent.count == 1)
    }
}
