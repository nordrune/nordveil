// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

private let now = ContinuousClock.now

private final class FakePicture: DecodedPicture {
    let text: String
    init(_ text: String) { self.text = text }
}

@MainActor
private func opened(_ backend: FakeBackend) async -> ShellModel {
    await backend.set(conversations: [conversation(1), conversation(2)])
    let model = ShellModel(
        backend: backend,
        decode: { data, pixels in
            FakePicture("\(String(decoding: data, as: UTF8.self)) \(pixels)")
        })
    await model.send(.phase(.active, at: now))?.value
    model.select("@1")
    return model
}

@MainActor
private func attachVideo(_ model: ShellModel) async {
    await model.attachVideo { _ in VideoClip(frame: Data("frame".utf8), seconds: 3) }
    _ = await model.settle { model.attachmentPicture != nil }
}

@MainActor
@Suite struct DraftPreviewTests {
    enum Ending: CaseIterable { case remove, leave, purge, send, replace }

    let backend = FakeBackend()

    @Test func photoOpensLargeBeforeItIsEncrypted() async {
        let model = await opened(backend)
        #expect(model.draftPreview == nil)
        model.openDraft()
        #expect(model.sheet == nil, "Nothing to look at")
        let hold = await backend.hold(.attach)
        let attach = Task { await model.attachPhoto { Data("original".utf8) } }
        await hold.reached()
        #expect(await model.settle { model.draftPreview == .photo })
        model.openDraft()
        #expect(model.sheet == .draft(.photo) && model.isStaging)
        await model.loadDraft()
        #expect((model.content.photo?.picture as? FakePicture)?.text == "original 4096")
        #expect(model.content.photo?.data == nil, "The original can hold a place")
        hold.release()
        await attach.value
        #expect(model.sheet == .draft(.photo) && model.content.photo != nil)
        model.sheet = nil
        #expect(model.content.photo == nil && model.attachment != nil, "Closing keeps the draft")
        model.openDraft()
        #expect(model.sheet == .draft(.photo))
    }

    @Test(arguments: Ending.allCases)
    func viewerGoesWithItsDraft(ending: Ending) async {
        let model = await opened(backend)
        await model.attachPhoto { Data([1]) }
        model.openDraft()
        await model.loadDraft()
        #expect(model.content.photo != nil)
        switch ending {
        case .remove: model.discardAttachment()
        case .leave: model.select("@2")
        case .purge: model.send(.phase(.background, at: now))
        case .send: model.submit("")
        case .replace: await model.attachFile(at: URL(filePath: "/tmp/a.pdf"))
        }
        #expect(model.sheet == nil && model.content.photo == nil && model.draftPreview == nil)
        await model.drainOutgoing()
    }

    @Test func removingADraftLeavesOtherSheetsOpen() async {
        let model = await opened(backend)
        await model.attachPhoto { Data([1]) }
        model.sheet = .settings
        model.openDraft()
        #expect(model.sheet == .settings)
        model.discardAttachment()
        #expect(model.sheet == .settings)
    }

    @Test func refusedPhotoClosesItsViewer() async {
        let model = await opened(backend)
        await backend.fail(.attach, with: .unreadableFile)
        let hold = await backend.hold(.attach)
        let attach = Task { await model.attachPhoto { Data([1]) } }
        await hold.reached()
        #expect(await model.settle { model.draftPreview != nil })
        model.openDraft()
        hold.release()
        await attach.value
        #expect(model.sheet == nil && model.alert?.title == "Could not attach this")
    }

    @Test func videoOpensOnceItIsEncryptedAndItsCopyGoesWithTheViewer() async {
        let model = await opened(backend)
        let hold = await backend.hold(.change("video 3"))
        let attach = Task { await attachVideo(model) }
        await hold.reached()
        #expect(await model.settle { model.attachmentPicture != nil })
        #expect(model.draftPreview == nil)
        hold.release()
        await attach.value
        model.openDraft()
        #expect(model.sheet == .draft(.video))
        await model.loadDraft()
        #expect(model.content.file?.lastPathComponent == "video_1.mp4")
        model.sheet = nil
        #expect(model.content.file == nil && model.attachment != nil)
        #expect(await backend.logged(.removeExport))
    }

    @Test func copyThatIsReadyAfterTheVideoWasRemovedIsDeleted() async {
        let model = await opened(backend)
        await attachVideo(model)
        model.openDraft()
        let hold = await backend.hold(.change("export"))
        let load = Task { await model.loadDraft() }
        await hold.reached()
        model.discardAttachment()
        hold.release()
        await load.value
        #expect(model.content.file == nil && model.sheet == nil && model.alert == nil)
        #expect(await backend.calls.contains(.removeExport))
    }

    @Test func fileHasNoPreview() async {
        let model = await opened(backend)
        await model.attachFile(at: URL(filePath: "/tmp/a.pdf"))
        #expect(model.attachment != nil && model.draftPreview == nil)
    }
}

@Suite struct PhotoSwipeTests {
    @Test(arguments: [
        (CGSize(width: 0, height: 120), 120.0, true), (CGSize(width: 0, height: 119), 119, false),
        (CGSize(width: 10, height: 40), 240, true), (CGSize(width: 10, height: 40), 239, false),
        (CGSize(width: 200, height: 150), 400, false),
        (CGSize(width: 0, height: -200), -400, false),
    ])
    func onlyAPullDownCloses(translation: CGSize, predicted: Double, closes: Bool) {
        let swipe = PhotoSwipe(
            translation: translation, predicted: CGSize(width: 0, height: predicted))
        #expect(swipe.closes == closes)
    }

    @Test func photoFollowsOnlyDownward() {
        let down = CGSize(width: 5, height: 30)
        #expect(PhotoSwipe(translation: down, predicted: down).offset == 30)
        let side = CGSize(width: 30, height: 5)
        #expect(PhotoSwipe(translation: side, predicted: side).offset == 0)
    }

    @Test func lastFingerOfAPinchDoesNotClose() {
        let far = CGSize(width: 0, height: 300)
        let pinch = PhotoSwipe(translation: far, predicted: far, sincePinch: 0.1)
        #expect(!pinch.closes && pinch.offset == 0)
        #expect(PhotoSwipe(translation: far, predicted: far, sincePinch: 1).closes)
    }
}
