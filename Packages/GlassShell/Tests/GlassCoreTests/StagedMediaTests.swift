// SPDX-License-Identifier: AGPL-3.0-only
import Dispatch
import Foundation
import Synchronization
import Testing

@testable import GlassCore

private let now = ContinuousClock.now
private let pdf = URL(filePath: "/tmp/a.pdf")

private final class FakePicture: DecodedPicture {}

private final class FakeDrafts: DraftStore {
    private let data = Mutex<Data?>(nil)

    func read() throws -> Data? { data.withLock { $0 } }
    func write(_ next: Data) throws { data.withLock { $0 = next } }
    func remove() throws { data.withLock { $0 = nil } }
}

@MainActor
private func opened(
    _ backend: FakeBackend, images: FakeImages = FakeImages(), voice: VoiceTools? = nil,
    drafts: (any DraftStore)? = nil,
    decode: @escaping DecodePicture = { _, _ in FakePicture() }
) async -> ShellModel {
    await backend.set(conversations: [conversation(1), conversation(2)])
    let model = ShellModel(
        backend: backend, decode: decode, images: images, voice: voice,
        drafts: drafts)
    await model.send(.phase(.active, at: now))?.value
    model.select("@1")
    return model
}

private let photo = MediaPick.photo { Data([1]) }
private let video = MediaPick.video(seconds: 7) { _ in VideoClip(frame: Data([1]), seconds: 7) }

private func sends(_ backend: FakeBackend) async -> [FakeBackend.Call] {
    await backend.calls.filter { if case .send = $0 { true } else { false } }
}

@Suite struct MediaSelectionTests {
    @Test func tapsKeepTheirOrderAndCountFromOne() {
        var selection = MediaSelection()
        for id in ["c", "a", "b"] { selection.toggle(id, room: 10) }
        #expect(selection.ids == ["c", "a", "b"])
        #expect(selection.place(of: "c") == 1 && selection.place(of: "b") == 3)
        #expect(selection.place(of: "z") == nil)
        selection.toggle("c", room: 10)
        #expect(selection.place(of: "a") == 1 && selection.place(of: "b") == 2)
    }

    @Test func fullSelectionTakesNoMoreButStillLetsGo() {
        var selection = MediaSelection()
        let marked = ["a", "b", "c"].map { selection.toggle($0, room: 2) }
        #expect(marked == [true, true, false] && selection.ids == ["a", "b"])
        #expect(selection.remaining(in: 2) == 0 && selection.remaining(in: 1) == 0)
        let changed = ["a", "c"].map { selection.toggle($0, room: 2) }
        #expect(changed == [true, true])
        #expect(selection.ids == ["b", "c"])
    }

    @Test func whatLeftTheLibraryIsNotSelected() {
        var selection = MediaSelection()
        for id in ["a", "b", "c"] { selection.toggle(id, room: 10) }
        selection.keep(["c", "a", "x"])
        #expect(selection.ids == ["a", "c"])
        selection.clear()
        #expect(selection.isEmpty && selection.count == 0)
    }

    @Test func onlyARefusalNeedsTheSystemPicker() {
        #expect(LibraryAccess.none.needsSystemPicker)
        for access in [LibraryAccess.unasked, .full, .limited] {
            #expect(!access.needsSystemPicker)
        }
    }

    @Test func itemKnowsWhatItIs() {
        let clip = RecentItem(id: "v", seconds: 5, date: nil)
        #expect(clip.isVideo && clip.kind.label == "Video, 0:05")
        #expect(RecentItem(id: "p", seconds: nil, date: nil).kind == .photo)
    }
}

@Suite struct MediaPanelLayoutTests {
    @Test func portraitPanelHasTheShapeOfAPhotoAndLeavesTheChatInSight() {
        let tall = MediaPanelLayout(width: 400, room: 700, fullHeight: 932)
        #expect(tall.height == 533 && tall.columns == 3)
        let wide = MediaPanelLayout(width: 560, room: 800, fullHeight: 951)
        #expect(wide.height == 570, "Not more than its share of the screen")
    }

    @Test(arguments: stride(from: 0, through: 900, by: 12).map { CGFloat($0) })
    func panelNeverLeavesItsRoom(room: CGFloat) {
        for (width, full) in [(369.0, 852.0), (560, 402), (434, 678), (560, 466)] {
            let layout = MediaPanelLayout(width: width, room: room, fullHeight: full)
            if room < MediaPanelLayout.minimumHeight {
                #expect(layout.height == nil)
            } else {
                #expect(layout.height.map { $0 <= room } == true)
                #expect(layout.height.map { $0 >= MediaPanelLayout.minimumHeight } == true)
            }
        }
    }

    @Test func lowPanelHasSmallerSquares() {
        let layout = MediaPanelLayout(width: 560, room: 230, fullHeight: 402)
        #expect(layout.columns == 5 && layout.height == 230)
        #expect(layout.side(width: 560, spacing: 2) == 110.4)
        let none = MediaPanelLayout(width: 0, room: 500, fullHeight: 900)
        #expect(none.height == nil && none.side(width: 0, spacing: 2) == 1)
    }

    @Test func windowMovesInStepsAndStaysInTheLibrary() {
        #expect(MediaWindow.around(0, count: 300) == 0..<60)
        #expect(MediaWindow.around(14, count: 300) == 0..<60)
        #expect(MediaWindow.around(100, count: 300) == 45..<150)
        #expect(MediaWindow.around(299, count: 300) == 240..<300)
        #expect(MediaWindow.around(5, count: 8) == 0..<8)
        #expect(MediaWindow.around(3, count: 0).isEmpty)
    }
}

@Suite struct ComposerLayoutTests {
    /// Heights of a line of body text at the standard size, AX3, and AX5.
    private static let lines: [CGFloat] = [ComposerLayout.line, 48, 64]

    private func layout(
        room: CGFloat, above: CGFloat = 0, line: CGFloat = ComposerLayout.line,
        hasChips: Bool = true, posture: Posture = .compactPortrait
    ) -> ComposerLayout {
        ComposerLayout(
            room: room, above: above, line: line, hasChips: hasChips, posture: posture,
            isLargeText: line > ComposerLayout.line)
    }

    @Test(arguments: [true, false])
    func standardTextKeepsItsSizeInPortrait(hasChips: Bool) {
        let portrait = layout(room: 420, hasChips: hasChips)
        #expect(portrait.chipSide == PhotoSize.staged && portrait.maxLines == 6)
        let low = layout(room: 164, hasChips: hasChips, posture: .compactLandscape)
        #expect(low.chipSide == PhotoSize.stagedLow && low.maxLines == 3)
    }

    @Test func largeTextOverTheKeyboardGivesUpLinesAndThenTheSizeOfTheChips() {
        let wide = layout(room: 164, line: 48, posture: .compactLandscape)
        #expect(wide.chipSide == PhotoSize.stagedLow && wide.maxLines == 1)
        let tight = layout(room: 150, line: 64, posture: .compactLandscape)
        #expect(tight.chipSide == PhotoSize.stagedTight && tight.maxLines == 1)
        let folded = layout(room: 254, line: 64)
        #expect(folded.chipSide == PhotoSize.staged && folded.maxLines == 1)
        let closed = layout(room: 420, line: 64)
        #expect(closed.chipSide == PhotoSize.staged && closed.maxLines == 3)
    }

    @Test(arguments: lines, Posture.allCases)
    func fieldStaysInItsRoom(line: CGFloat, posture: Posture) {
        for above in [0, 60] as [CGFloat] {
            let least =
                ComposerLayout.padding * 2 + line + Space.sm + PhotoSize.stagedTight
                + (above > 0 ? above + Space.sm : 0)
            for room in stride(from: least, through: 900, by: 7) {
                let layout = layout(room: room, above: above, line: line, posture: posture)
                let used =
                    least - line - PhotoSize.stagedTight + layout.chipSide
                    + line * CGFloat(layout.maxLines)
                #expect(used <= room)
            }
        }
    }

    @Test func thereIsAlwaysOneLineAndNothingShrinksBeforeItIsMeasured() {
        #expect(layout(room: 20, line: 64).maxLines == 1)
        let first = layout(room: -16)
        #expect(first.chipSide == PhotoSize.staged && first.maxLines == 6)
    }
}

@MainActor
@Suite struct MediaPanelStateTests {
    @Test func anotherPanelKeepsWhatWasBeforeTheFirst() {
        var state = MediaPanelState()
        state.show()
        #expect(state == MediaPanelState(), "Nothing is open")
        state.open(.photos, isFocused: true)
        #expect(state.current == .photos && state.returnsFocus && !state.wasShown)
        state.show()
        state.open(.camera, isFocused: false)
        #expect(state.current == .camera && state.returnsFocus && state.wasShown)
        state.close()
        #expect(state == MediaPanelState())
        state.open(.photos, isFocused: false)
        #expect(!state.returnsFocus && !state.wasShown)
    }

    @Test func panelStaysWithItsChat() async {
        let model = await opened(FakeBackend())
        model.mediaPanel.open(.photos, isFocused: true)
        model.select("@1")
        #expect(model.mediaPanel.current == .photos, "Folding selects the same chat again")
        model.select("@2")
        #expect(model.mediaPanel == MediaPanelState())
        model.mediaPanel.open(.camera, isFocused: false)
        model.select(nil)
        #expect(model.mediaPanel == MediaPanelState())
    }

    @Test func whatReplacesTheComposerClosesThePanel() async {
        let model = await opened(FakeBackend())
        model.mediaPanel.open(.photos, isFocused: true)
        model.beginSearch()
        #expect(model.search != nil && model.mediaPanel == MediaPanelState())
        model.endSearch()
        model.mediaPanel.open(.photos, isFocused: true)
        model.beginPicking(message(1))
        #expect(model.picked != nil && model.mediaPanel == MediaPanelState())
    }

    @Test func purgeClosesThePanel() async {
        let model = await opened(FakeBackend())
        model.mediaPanel.open(.photos, isFocused: true)
        model.showFailure(ChatFailure.unreadableFile)
        #expect(model.mediaPanel == MediaPanelState())
    }

    @Test func chatLosingWriteOrFileAccessClosesThePanel() async {
        let model = await opened(FakeBackend())
        model.mediaPanel.open(.photos, isFocused: true)
        model.edit("@1") { $0.status = .readOnly }
        #expect(model.mediaPanel == MediaPanelState())

        model.edit("@1") { $0.status = .ready }
        model.mediaPanel.open(.camera, isFocused: false)
        model.edit("@1") { $0.status = .closed("Left") }
        #expect(model.mediaPanel == MediaPanelState())

        model.edit("@1") { $0.status = .ready }
        model.mediaPanel.open(.photos, isFocused: true)
        model.edit("@1") { $0.canSendFiles = false }
        #expect(model.mediaPanel == MediaPanelState())
    }
}

@MainActor
@Suite struct StagingLaneTests {
    @Test func onlySoManyRunAndTheRestKeepTheirOrder() async {
        let lane = StagingLane(limit: 2)
        let holds = (0..<4).map { _ in Hold() }
        let begun = Mutex<[Int]>([])
        let tasks = holds.indices.map { index in
            Task {
                try await lane.run {
                    begun.withLock { $0.append(index) }
                    await holds[index].pass()
                }
            }
        }
        await holds[0].reached()
        await holds[1].reached()
        for _ in 0..<100 { await Task.yield() }
        #expect(begun.withLock { $0 } == [0, 1])
        tasks[2].cancel()
        await #expect(throws: CancellationError.self) { try await tasks[2].value }
        holds[1].release()
        await holds[3].reached()
        #expect(begun.withLock { $0 } == [0, 1, 3], "What was given up is passed over")
        holds[0].release()
        holds[3].release()
        for task in [tasks[0], tasks[1], tasks[3]] { _ = await task.result }
        #expect(await finishesBoth(lane), "Every place is free again")
    }

    private func finishesBoth(_ lane: StagingLane) async -> Bool {
        let both = [Hold(), Hold()]
        let tasks = both.map { hold in Task { try await lane.run { await hold.pass() } } }
        for hold in both { await hold.reached() }
        both.forEach { $0.release() }
        for task in tasks { if case .failure = await task.result { return false } }
        return true
    }
}

@MainActor
@Suite struct StagedMediaTests {
    let backend = FakeBackend()

    @Test func severalWaitInTheOrderTheyWereChosen() async {
        let model = await opened(backend)
        let work = model.attach([photo, video, .file(pdf)])
        let kinds: [Message.Attachment] = [.photo, .video(seconds: 7), .file(name: "a.pdf")]
        #expect(model.attachments.map(\.kind) == kinds)
        #expect(model.isStaging && model.attachmentRoom == 7)
        await work.value
        #expect(!model.isStaging && model.alert == nil)
        #expect(model.attachments.compactMap(\.file?.name) == ["IMG.jpg", "video_1.mp4", "a.pdf"])
        await model.attachPhoto { Data([2]) }
        #expect(model.attachments.count == 4, "The next one joins them")
        #expect(Set(model.attachments.map(\.id)).count == 4)
    }

    @Test func textAndReplyGoWithTheFirstAndTheRestFollows() async {
        let model = await opened(backend)
        await model.attach([video, photo, .file(pdf)]).value
        model.replyTarget = message(4, "question")
        model.drafts["@1"] = "look"
        #expect(await model.send("look"))
        #expect(
            await sends(backend) == [
                .send("look", "@1", 4), .send("", "@1", nil), .send("", "@1", nil),
            ])
        #expect(await backend.sentFiles == ["video_1.mp4", "IMG.jpg", "a.pdf"])
        #expect(model.attachments.isEmpty && model.replyTarget == nil)
        #expect(model.drafts["@1"] == nil && model.outgoing.isEmpty)
    }

    @Test func sendWhilePreparingKeepsTheOrder() async {
        let model = await opened(backend)
        let hold = Hold()
        let slow = MediaPick.video { _ in
            await hold.pass()
            return VideoClip(frame: Data([1]), seconds: 3)
        }
        let work = model.attach([slow, photo])
        #expect(model.submit("both") != nil, "At once, before anything was read")
        #expect(model.attachments.isEmpty && model.outgoing.map(\.text) == ["both", ""])
        await hold.reached()
        #expect(await sends(backend).isEmpty, "The photo is ready and waits for the video")
        hold.release()
        await work.value
        await model.drainOutgoing()
        #expect(await backend.sentFiles == ["video_1.mp4", "IMG.jpg"])
        #expect(await sends(backend) == [.send("both", "@1", nil), .send("", "@1", nil)])
    }

    @Test func removingOneLeavesTheOthers() async throws {
        let model = await opened(backend)
        await model.attach([photo, .file(pdf), video]).value
        let file = try #require(model.attachments.dropFirst().first)
        model.discardAttachment(file.id)
        #expect(model.attachments.map(\.kind) == [.photo, .video(seconds: 7)])
        #expect(await backend.logged(.discard("a.pdf")))
        #expect(await !backend.calls.contains(.discard("IMG.jpg")))
        model.discardAttachment(file.id)
        #expect(model.attachments.count == 2, "It is gone already")
        model.discardAttachment()
        #expect(model.attachments.isEmpty)
        #expect(await backend.logged(.discard("IMG.jpg")))
        #expect(await backend.logged(.discard("video_1.mp4")))
    }

    @Test func removingOneThatIsBeingMadeDeletesItsSource() async throws {
        let model = await opened(backend)
        let hold = Hold()
        let cleaned = Mutex(0)
        let slow = MediaPick.video { _ in
            await hold.pass()
            return VideoClip(frame: Data([1]), seconds: 3)
        } cleanUp: {
            cleaned.withLock { $0 += 1 }
        }
        let work = model.attach([slow, photo])
        await hold.reached()
        model.discardAttachment(try #require(model.attachments.first).id)
        hold.release()
        await work.value
        #expect(model.attachments.map(\.kind) == [.photo] && model.alert == nil)
        #expect(cleaned.withLock { $0 } > 0)
        #expect(await backend.logged(.discard("video_1.mp4")))
    }

    @Test func oneThatFailsLeavesTheOthers() async {
        let model = await opened(backend)
        let broken = MediaPick.photo { throw ChatFailure.unreadableFile }
        await model.attach([photo, broken, video]).value
        #expect(model.attachments.map(\.kind) == [.photo, .video(seconds: 7)])
        #expect(model.alert?.title == "Could not attach this" && !model.isStaging)
    }

    @Test func whatDoesNotFitIsGivenUpAndReported() async {
        let model = await opened(backend)
        await model.attach(Array(repeating: photo, count: 8)).value
        let cleaned = Mutex(0)
        let clip = MediaPick.video { _ in
            VideoClip(frame: Data([1]), seconds: 3)
        } cleanUp: {
            cleaned.withLock { $0 += 1 }
        }
        #expect(model.attachmentRoom == 2 && model.canAttach)
        await model.attach([photo, photo, clip]).value
        #expect(model.attachments.count == MediaSelection.limit && !model.canAttach)
        #expect(model.alert?.title == "Not everything was attached")
        #expect(cleaned.withLock { $0 } == 1, "Its recording is deleted")
        #expect(model.attachments.allSatisfy { $0.kind == .photo })
    }

    @Test func chatWithoutFilesTakesNothing() async {
        let model = await opened(backend)
        model.edit("@1") { $0.canSendFiles = false }
        await model.attach([photo, video]).value
        #expect(model.attachments.isEmpty && model.alert == nil)
        #expect(await !backend.calls.contains(.attach))
    }

    @Test func voiceMessageMakesWayForAPhoto() async {
        let voice = FakeVoice()
        let model = await opened(backend, voice: voice.tools)
        await model.startRecording()
        await model.finishRecording()
        #expect(model.attachment?.kind == .voice(seconds: 2))
        #expect(model.attachmentRoom == MediaSelection.limit)
        await model.attach([photo, video]).value
        #expect(model.attachments.map(\.kind) == [.photo, .video(seconds: 7)])
        #expect(await backend.logged(.discard("voice_1.m4a")))
        await model.startRecording()
        #expect(model.recording == nil, "Not beside photos")
    }

    // MARK: Full size

    @Test func fullSizeIsForAllPhotosAndTheNextOnes() async {
        let model = await opened(backend)
        await model.attach([photo, video, photo]).value
        #expect(model.canChooseSize && !model.isFullSize)
        await model.setFullSize(true)?.value
        #expect(model.isFullSize)
        #expect(
            model.attachments.compactMap(\.file?.name) == ["HD.jpg", "video_1.mp4", "HD.jpg"])
        #expect(await !backend.calls.contains(.discard("video_1.mp4")))
        await model.attachPhoto { Data([2]) }
        #expect(model.isFullSize && model.attachments.last?.file?.name == "HD.jpg")
        await model.setFullSize(false)?.value
        #expect(await model.send(""))
        #expect(await backend.sentFiles == ["IMG.jpg", "video_1.mp4", "IMG.jpg", "IMG.jpg"])
    }

    @Test func videosAloneHaveNoSizeToChoose() async {
        let model = await opened(backend)
        await model.attach([video, .file(pdf)]).value
        #expect(!model.canChooseSize && !model.isFullSize && model.setFullSize(true) == nil)
    }

    @Test func photoThatIsTooLargeGoesBackAlone() async {
        let refusals = Mutex(1)
        let images = FakeImages(photo: {
            if refusals.withLock({ left in
                defer { left -= 1 }
                return left > 0
            }) {
                throw ChatFailure.fileTooLarge
            }
        })
        let model = await opened(backend, images: images)
        await model.attach([photo, photo]).value
        await model.setFullSize(true)?.value
        #expect(await model.settle { !model.isStaging })
        #expect(model.attachments.compactMap(\.file?.name).sorted() == ["HD.jpg", "IMG.jpg"])
        #expect(!model.isFullSize && model.canChooseSize, "The switch can try again")
        #expect(model.alert?.title == "Could not attach this")
    }

    @Test(arguments: [true, false])
    func pasteThatIsStillReadTakesTheSizeOfTheSubmit(isFullSize: Bool) async {
        let model = await opened(backend)
        await model.attach([photo]).value
        if !isFullSize { await model.setFullSize(true)?.value }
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
        await model.setFullSize(isFullSize)?.value
        model.submit("")
        hold.release()
        await paste.value
        await model.drainOutgoing()
        let name = isFullSize ? "HD.jpg" : "IMG.jpg"
        #expect(await backend.sentFiles == [name, name])
    }

    // MARK: Pictures and the viewer

    @Test func pictureOfThePickerShowsAtOnceAndGoesAlong() async {
        let model = await opened(backend)
        let small = FakePicture()
        let hold = Hold()
        let pick = MediaPick.photo(placeholder: small) {
            await hold.pass()
            return Data([1])
        }
        let work = model.attach([pick])
        #expect(model.attachments.first?.picture === small)
        #expect(model.attachments.first?.preview == .photo)
        model.submit("")
        #expect(model.outgoing.first?.picture === small)
        hold.release()
        await work.value
        await model.drainOutgoing()
        #expect(model.outgoing.isEmpty)
    }

    /// Decodes the original only when `gate` opens, and the preview of the core at once or never.
    private func slowDecoder(
        _ original: FakePicture, preview: FakePicture?, gate: DispatchSemaphore
    ) -> DecodePicture {
        { data, _ in
            guard data == Data([1]) else { return preview }
            _ = gate.wait(timeout: .now() + 10)
            return original
        }
    }

    @Test(arguments: [photo, video], [true, false])
    func pictureLandsWhenTheFileIsReadyFirst(pick: MediaPick, hasPreview: Bool) async {
        let (original, small) = (FakePicture(), FakePicture())
        let gate = DispatchSemaphore(value: 0)
        let model = await opened(
            backend,
            decode: slowDecoder(original, preview: hasPreview ? small : nil, gate: gate))
        await model.attach([pick]).value
        #expect(model.attachments.first?.file != nil, "Ready before its picture")
        #expect(model.attachments.first?.picture !== original)
        gate.signal()
        #expect(await model.settle { model.attachments.first?.picture === original })
        #expect(model.attachments.first?.preview != nil)
    }

    @Test func pictureFollowsAReadyFileIntoItsMessage() async {
        let original = FakePicture()
        let gate = DispatchSemaphore(value: 0)
        let model = await opened(
            backend, decode: slowDecoder(original, preview: nil, gate: gate))
        await model.attach([photo]).value
        let hold = await backend.hold(.send("", "@1", nil))
        model.submit("")
        await hold.reached()
        #expect(model.outgoing.count == 1 && model.outgoing.first?.picture == nil)
        gate.signal()
        #expect(await model.settle { model.outgoing.first?.picture === original })
        hold.release()
        await model.drainOutgoing()
    }

    @Test func viewerShowsTheTappedOneAndClosesOnlyWithIt() async throws {
        let model = await opened(backend)
        await model.attach([photo, video]).value
        #expect(await model.settle { model.attachments.allSatisfy { $0.preview != nil } })
        let ids = model.attachments.map(\.id)
        model.openDraft(ids[1])
        #expect(model.sheet == .draft(ids[1], .video))
        await model.loadDraft()
        #expect(model.content.file?.lastPathComponent == "video_1.mp4")
        model.discardAttachment(ids[0])
        #expect(model.sheet == .draft(ids[1], .video), "Another one was removed")
        model.discardOpenDraft()
        #expect(model.sheet == nil && model.attachments.isEmpty)
    }

    // MARK: Leaving

    @Test func allThatAreReadyComeBackInOrder() async {
        let store = FakeDrafts()
        let model = await opened(backend, drafts: store)
        await model.attach([photo, video, .file(pdf)]).value
        model.select("@2")
        #expect(model.attachments.isEmpty && model.draftLines["@1"] == "Photo and 2 more")
        model.send(.phase(.background, at: now))
        let next = await opened(backend, drafts: store)
        #expect(next.attachments.compactMap(\.file?.name) == ["IMG.jpg", "video_1.mp4", "a.pdf"])
        #expect(await next.settle { next.attachments.first?.picture != nil })
        #expect(!next.canChooseSize, "The originals did not wait")
        #expect(await next.send("here"))
        #expect(await backend.sentFiles == ["IMG.jpg", "video_1.mp4", "a.pdf"])
    }

    @Test func purgeKeepsWhatIsReadyAndGivesUpTheRest() async {
        let model = await opened(backend)
        let hold = Hold()
        let slow = MediaPick.video { _ in
            await hold.pass()
            return VideoClip(frame: Data([1]), seconds: 3)
        }
        let work = model.attach([slow, .file(pdf)])
        await hold.reached()
        #expect(await model.settle { model.attachments.last?.file != nil })
        model.send(.phase(.background, at: now))
        #expect(model.attachments.isEmpty)
        hold.release()
        await work.value
        await model.send(.phase(.active, at: now))?.value
        #expect(model.attachments.compactMap(\.file?.name) == ["a.pdf"] && model.alert == nil)
        #expect(await backend.logged(.discard("video_1.mp4")))
    }

    @Test func draftOfAnOlderVersionStillOpens() throws {
        let old = #"{"reply":4}"#
        let draft = try JSONDecoder().decode(HeldDraft.self, from: Data(old.utf8))
        #expect(draft.reply == 4 && draft.others == nil && draft.files.isEmpty)
        #expect(draft.label == nil)
    }
}
