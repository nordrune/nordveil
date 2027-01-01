// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

private func sent(_ json: Data) throws -> Message {
    try #require(WireReply.decode(ItemsReply.self, from: json).entries.first?.message)
}

private func updated(_ json: Data) throws -> Message {
    try #require(WireReply.decode(ItemReply.self, from: json).entry?.message)
}

private func command(_ prefix: String) -> String {
    Fixture.mediaLines.first { $0.command?.hasPrefix(prefix) == true }!.command!
}

private func object(_ command: String) throws -> JSONValue {
    let start = try #require(command.range(of: " json "))
    return try JSONDecoder().decode(JSONValue.self, from: Data(command[start.upperBound...].utf8))
}

@Suite struct MediaWireTests {
    @Test(arguments: [
        ("voice_1", StagedFile.Kind.voice(seconds: 2), ""),
        ("video_1", .video(preview: "data:image/jpg;base64,/9j/2Q==", seconds: 3), "look"),
    ])
    func mediaIsSentLikeTheRecording(name: String, kind: StagedFile.Kind, text: String) throws {
        let line = try #require(
            Fixture.mediaLines.first {
                $0.command?.hasPrefix("/_send") == true && $0.command?.contains(name) == true
            }?.command)
        let recorded = try #require(object(line).array?.first)
        let source = try JSONDecoder().decode(
            FileSource.self, from: JSONEncoder().encode(#require(recorded["fileSource"])))
        let ours = WireCommand.send(
            .contact(3), text: text, quoting: nil,
            file: StagedFile(source: source, kind: kind, size: 1))
        #expect(try object(ours.text).array == [recorded])
    }

    @Test func voiceAndVideoCarryTheirLength() throws {
        let voice = try sent(Fixture.media("/_send"))
        #expect(voice.attachment == .voice(seconds: 2) && voice.isPlayable && !voice.isEditable)
        #expect(voice.summary == "Voice message, 0:02")
        let video = try sent(Fixture.media("/_create *1", last: true))
        #expect(video.attachment == .video(seconds: 3) && video.opensAsVideo && video.isEditable)
    }

    /// The core takes plain text for a video as well, and then the picture is gone for everyone.
    @Test func newCaptionKeepsThePictureAndTheLength() async throws {
        let link = ScriptedLink([("/_update", Fixture.media("/_update item @3 9"))])
        let edit = command("/_update item @3 9")
        let video = try updated(Fixture.media("/_update item @3 9"))
        #expect(video.isEditable && video.isEdited && video.editText == "look again")
        _ = try await ChatClient(link: link).update(
            video, in: .contact(3), text: "look again", mentions: [:])
        let ours = try #require(await link.sent.last)
        #expect(ours.hasPrefix("/_update item @3 9 live=off json "))
        #expect(try object(ours) == object(edit))
    }

    @Test func othersMediaCannotBeEdited() throws {
        let received = Fixture.mediaLines.filter { $0.command == nil }.compactMap {
            if case .newMessages(let entries) = ChatEvent(json: $0.json) {
                entries.first
            } else {
                nil
            }
        }
        #expect(received.count >= 3)
        #expect(received.allSatisfy { $0.message?.isEditable == false })
        #expect(received.allSatisfy { $0.message?.content == nil })
    }

    @Test func refusedVoiceSaysWhy() {
        #expect(throws: ChatFailure.featureNotAllowed) {
            try WireReply.decode(ItemsReply.self, from: Fixture.media("/_send #1"))
        }
    }

    @Test func filesOfOtherAppsCanBeUnencrypted() throws {
        let plain = try JSONDecoder().decode(FileSource.self, from: Data(#"{"filePath":"a"}"#.utf8))
        #expect(plain.cryptoArgs == nil)
    }

    @Test func rawVideoIsDeletedOnceItIsEncrypted() async throws {
        let link = ScriptedLink()
        let client = ChatClient(link: link)
        let raw = URL(filePath: "/tmp/video.mp4")
        let staged = try await client.stageVideo(at: raw, VideoClip(frame: Data([1]), seconds: 4))
        #expect(staged.name.hasPrefix("video_") && staged.preview != nil)
        #expect(await link.sent == ["encrypt video.mp4", "remove capture video.mp4"])
    }
}

@MainActor
final class FakeVoice: VoiceRecorder, VoicePlayer {
    var log: [String] = []
    var seconds = 2.4
    var permission: Hold?
    var refusal: VoiceFailure?
    /// Off for a recorder that starts although it was cancelled meanwhile.
    var noticesCancel = true
    private var order = 0
    var events: RecorderEvents?
    var paused: (@MainActor (Bool) -> Void)?
    var duration = 5.0
    var position = 0.0
    var rate = 1.0

    var tools: VoiceTools { VoiceTools(recorder: self, player: self) }

    func start(into file: URL, limit: Int, events: RecorderEvents) async throws {
        order += 1
        let order = order
        await permission?.pass()
        if noticesCancel, order != self.order { throw CancellationError() }
        if let refusal { throw refusal }
        self.events = events
        log.append("record")
    }
    /// Records on into another file, like at the limit. False when there is none.
    func moveOn(after seconds: Double = 300) async -> Bool {
        guard await events?.nextFile() != nil else { return false }
        events?.movedOn(seconds)
        return true
    }
    func finish() -> Double {
        order += 1
        log.append("finish")
        return seconds
    }
    func cancel() {
        order += 1
        log.append("cancel")
    }

    func open(_ sound: Data, paused: @escaping @MainActor (Bool) -> Void) throws {
        self.paused = paused
        log.append("open \(String(decoding: sound, as: UTF8.self))")
    }
    func play() async throws { log.append("play") }
    func pause() { log.append("pause") }
    func close() { log.append("close") }
}

private let removal = FakeBackend.Call.change("remove capture voice.m4a")

@MainActor
private func opened(
    _ backend: FakeBackend, _ voice: FakeVoice, canSendVoice: Bool = true
) async -> ShellModel {
    var chat = conversation(1)
    chat.canSendVoice = canSendVoice
    await backend.set(conversations: [chat, conversation(2)])
    let model = ShellModel(backend: backend, voice: voice.tools)
    await model.send(.phase(.active, at: .now))?.value
    model.select("@1")
    return model
}

@MainActor
@Suite struct VoiceRecordingTests {
    let backend = FakeBackend()
    private let voice = FakeVoice()

    @Test func recordingWaitsInTheComposer() async {
        let model = await opened(backend, voice)
        await model.startRecording()
        #expect(model.keepsScreenOn)
        await model.finishRecording()
        #expect(model.recording == nil && !model.keepsScreenOn)
        #expect(model.attachment?.kind == .voice(seconds: 2))
        #expect(await model.send(""))
        #expect(model.attachment == nil)
    }

    @Test func chatThatForbidsVoiceNeverRecords() async {
        let model = await opened(backend, voice, canSendVoice: false)
        await model.startRecording()
        #expect(model.recording == nil && voice.log.isEmpty)
    }

    @Test func leavingTheAppDeletesTheRecording() async {
        let model = await opened(backend, voice)
        await model.startRecording()
        model.send(.phase(.background, at: .now))
        #expect(model.recording == nil && voice.log == ["record", "cancel"])
        for _ in 0..<100 { await Task.yield() }
        #expect(await backend.calls.contains(removal))
        #expect(model.attachment == nil)
    }

    /// The permission can be granted long after the chat was closed.
    @Test(arguments: [true, false])
    func lateMicrophoneIsTurnedOffAgain(noticesCancel: Bool) async {
        let model = await opened(backend, voice)
        voice.noticesCancel = noticesCancel
        let hold = Hold()
        voice.permission = hold
        let start = Task { await model.startRecording() }
        await hold.reached()
        model.select("@2")
        hold.release()
        await start.value
        #expect(voice.log == (noticesCancel ? ["cancel"] : ["cancel", "record", "cancel"]))
        #expect(await backend.calls.contains(removal))
        #expect(model.recording == nil && model.alert == nil)
    }

    @Test(arguments: [true, false])
    func outdatedStartLeavesTheNewRecordingAlone(noticesCancel: Bool) async {
        let model = await opened(backend, voice)
        voice.noticesCancel = noticesCancel
        let hold = Hold()
        voice.permission = hold
        let outdated = Task { await model.startRecording() }
        await hold.reached()
        model.cancelRecording()
        #expect(voice.log == ["cancel"], "At once, not when the start is through")
        voice.permission = nil
        await model.startRecording()
        hold.release()
        await outdated.value
        #expect(voice.log.filter { $0 == "cancel" }.count == 1)
        #expect(await backend.calls.filter { $0 == removal }.count == 1)
        guard case .active = model.recording else {
            Issue.record("Expected a recording, got \(String(describing: model.recording))")
            return
        }
        await model.finishRecording()
        #expect(model.attachment?.kind == .voice(seconds: 2) && model.alert == nil)
    }

    @Test func refusedMicrophoneLeavesNothing() async {
        let model = await opened(backend, voice)
        voice.refusal = .microphoneOff
        await model.startRecording()
        #expect(model.recording == nil && model.alert?.title == "Could not record")
        #expect(await backend.calls.contains(removal))
    }

    @Test func slipOfTheFingerIsNotAMessage() async {
        let model = await opened(backend, voice)
        voice.seconds = 0.2
        await model.startRecording()
        await model.finishRecording()
        #expect(model.attachment == nil && model.alert == nil)
        #expect(await backend.calls.contains(removal))
    }

    /// The two permissions do not depend on each other.
    @Test func voiceNeedsNoPermissionForFiles() async {
        let model = await opened(backend, voice)
        model.edit("@1") { $0.canSendFiles = false }
        await model.attachPhoto { Data([1]) }
        #expect(await !backend.calls.contains(.attach))
        await model.startRecording()
        await model.finishRecording()
        #expect(model.attachment != nil)
    }

    @Test func chatThatEndsMeanwhileKeepsNoRecording() async {
        let model = await opened(backend, voice)
        await model.startRecording()
        model.edit("@1") { $0.status = .closed("Contact deleted") }
        await model.finishRecording()
        #expect(model.attachment == nil)
        #expect(await backend.calls.contains(removal))
    }

    @Test func phoneCallKeepsWhatWasSaid() async {
        let model = await opened(backend, voice)
        await model.startRecording()
        voice.events?.ended()
        #expect(await model.settle { model.attachment != nil })
        #expect(voice.log == ["record", "finish"] && model.alert == nil)
    }
}

@MainActor
@Suite struct LongRecordingTests {
    private static let part = FakeBackend.Call.change("voice 300")
    private static let discard = FakeBackend.Call.discard("voice_1.m4a")
    let backend = FakeBackend()
    private let voice = FakeVoice()

    /// Two full parts, and a third one that is still being recorded.
    private func inThirdPart(_ store: (any DraftStore)? = nil) async -> ShellModel {
        await backend.set(conversations: [conversation(1), conversation(2)])
        let model = ShellModel(backend: backend, voice: voice.tools, drafts: store)
        await model.send(.phase(.active, at: .now))?.value
        model.select("@1")
        await model.startRecording()
        #expect(await voice.moveOn())
        #expect(await voice.moveOn())
        #expect(model.recordingPart == 3 && model.recording != .starting)
        #expect(await model.settle { model.voiceParts.allSatisfy { $0.file != nil } })
        return model
    }

    private func count(_ call: FakeBackend.Call) async -> Int {
        await backend.calls.filter { $0 == call }.count
    }

    private func sends() async -> [FakeBackend.Call] {
        await backend.calls.filter { if case .send = $0 { true } else { false } }
    }

    @Test func partsWaitUntilTheyAreSentInOrder() async {
        let model = await inThirdPart()
        #expect(await sends().isEmpty && model.outgoing.isEmpty, "Nobody has asked for it")
        await model.finishRecording()
        #expect(model.voiceParts.map(\.seconds) == [300, 300])
        #expect(model.attachment?.kind == .voice(seconds: 2) && model.alert == nil)
        #expect(await sends().isEmpty)
        model.replyTarget = message(4, "question")
        #expect(await model.send("listen"))
        #expect(
            await sends() == [
                .send("listen", "@1", 4), .send("", "@1", nil), .send("", "@1", nil),
            ])
        #expect(model.voiceParts.isEmpty && model.attachment == nil && model.outgoing.isEmpty)
        #expect(await count(Self.discard) == 0)
    }

    @Test func sendWhileRecordingTakesAllParts() async {
        let model = await inThirdPart()
        let hold = await backend.hold(.send("", "@1", nil))
        #expect(model.submit("") != nil && model.recording == nil)
        #expect(
            model.outgoing.map(\.attachment) == [
                .voice(seconds: 300), .voice(seconds: 300), .voice(seconds: 2),
            ])
        await hold.reached()
        hold.release()
        await model.drainOutgoing()
        #expect(await sends().count == 3)
    }

    @Test(arguments: [true, false])
    func trashDeletesAllParts(whileRecording: Bool) async {
        let model = await inThirdPart()
        if whileRecording {
            model.cancelRecording()
        } else {
            await model.finishRecording()
            model.discardAttachment()
        }
        #expect(model.voiceParts.isEmpty && model.attachment == nil && model.recording == nil)
        #expect(await model.settle { model.alert == nil })
        for _ in 0..<200 where await count(Self.discard) < (whileRecording ? 2 : 3) {
            // sleep-ok: bounded poll for a deletion that runs on its own
            try? await Task.sleep(for: .milliseconds(1))
        }
        #expect(await count(Self.discard) == (whileRecording ? 2 : 3))
    }

    /// Stopped right after the limit, so there is nothing in the last part.
    @Test(arguments: [true, false])
    func emptyLastPartKeepsTheOthers(isSent: Bool) async {
        let model = await inThirdPart()
        voice.seconds = 0.1
        if isSent {
            #expect(await model.send(""))
            await model.drainOutgoing()
            #expect(await sends().count == 2)
        } else {
            await model.finishRecording()
            #expect(model.voiceParts.count == 1 && model.attachment?.kind == .voice(seconds: 300))
        }
    }

    /// The next file is there before the limit, and the user stops in between.
    @Test func unusedNextFileIsDeleted() async {
        let model = await opened(backend, voice)
        await model.startRecording()
        #expect(await voice.events?.nextFile() != nil && model.nextCapture != nil)
        await model.finishRecording()
        #expect(model.nextCapture == nil && model.voiceParts.isEmpty)
        #expect(await backend.logged(removal))
        #expect(await voice.events?.nextFile() == nil, "A late question gets no file")
        #expect(model.nextCapture == nil)
    }

    @Test func lastPartEndsWithAWord() async {
        let model = await opened(backend, voice)
        await model.startRecording()
        for _ in 1..<VoiceRecording.maximumParts { #expect(await voice.moveOn()) }
        #expect(await !voice.moveOn(), "A forgotten recording ends")
        voice.seconds = 300
        voice.events?.ended()
        #expect(await model.settle { model.attachment != nil })
        #expect(model.alert?.title == "The recording has ended")
        #expect(model.voiceParts.count == VoiceRecording.maximumParts - 1)
        #expect(await sends().isEmpty)
    }

    @Test func failedPartIsReportedAndTheOthersStay() async {
        let model = await opened(backend, voice)
        await model.startRecording()
        await backend.fail(Self.part, with: .fileTooLarge)
        #expect(await voice.moveOn())
        #expect(await model.settle { model.alert != nil && model.voiceParts.isEmpty })
        await backend.fail(Self.part, with: nil)
        #expect(await voice.moveOn())
        await model.finishRecording()
        #expect(await model.settle { model.voiceParts.first?.file != nil })
        #expect(model.voiceParts.count == 1 && model.attachment != nil)
    }

    /// Leaving ends the microphone, and what was finished before that is a draft like any other.
    @Test func finishedPartsOutliveLeavingTheApp() async {
        let model = await inThirdPart()
        model.send(.phase(.background, at: .now))
        #expect(model.recording == nil && model.voiceParts.isEmpty && model.attachment == nil)
        #expect(model.held["@1"]?.files.count == 2)
        await model.send(.phase(.active, at: .now))?.value
        #expect(model.voiceParts.count == 1 && model.attachment?.kind == .voice(seconds: 300))
        #expect(await count(Self.discard) == 0)
        #expect(await model.send(""))
        #expect(await sends().count == 2)
    }

    @Test func callInTheAppKeepsWhatWasSaid() async {
        let model = await inThirdPart()
        voice.seconds = 299.5
        model.makeRoomForCall()
        #expect(model.recording == nil && model.isStaging && voice.log.last == "finish")
        #expect(model.alert == nil)
        #expect(await model.settle { model.attachment != nil })
        #expect(model.voiceParts.count == 2)
        #expect(await sends().isEmpty)
    }

    @Test func manualStopNearTheLimitDoesNotAlert() async {
        let model = await opened(backend, voice)
        await model.startRecording()
        voice.seconds = 299.5
        await model.finishRecording()
        #expect(model.attachment?.kind == .voice(seconds: 300) && model.alert == nil)
    }

    @Test func discardingOrSwitchingRightAfterCallDropsTheRecording() async {
        let model = await inThirdPart()
        model.makeRoomForCall()
        #expect(model.isStaging)
        model.select("@2")
        #expect(await model.settle { !model.isStaging })
        #expect(model.attachment == nil && model.voiceParts.isEmpty)
    }

    @Test func forgottenDraftDeletesAllParts() async {
        let model = await inThirdPart()
        await model.finishRecording()
        model.select("@2")
        #expect(model.held["@1"]?.files.count == 3 && model.voiceParts.isEmpty)
        model.forgetDraft(of: "@1")
        for _ in 0..<200 where await count(Self.discard) < 3 {
            // sleep-ok: bounded poll for a deletion that runs on its own
            try? await Task.sleep(for: .milliseconds(1))
        }
        #expect(await count(Self.discard) == 3)
    }

    @Test func draftsOfOlderVersionsStillOpen() throws {
        let old = Data(#"{"reply":4}"#.utf8)
        #expect(try JSONDecoder().decode(HeldDraft.self, from: old) == HeldDraft(reply: 4))
    }
}

@Suite struct RecordingClockTests {
    private func clock(_ seconds: Double, part: Int = 1) -> RecordingClock {
        let start = Date(timeIntervalSince1970: 1_000)
        return RecordingClock(since: start, now: start.addingTimeInterval(seconds), part: part)
    }

    @Test(arguments: [
        (0.0, RecordingClock.Stage.running, nil), (269.8, .running, nil),
        (270, .closing, "Part 2 in 0:30"), (289.5, .closing, "Part 2 in 0:11"),
        (290, .ending, "Part 2 in 0:10"), (300, .ending, "Part 2 in 0:00"),
        (400, .ending, "Part 2 in 0:00"), (-5, .running, nil),
    ])
    func warnsInTheLastHalfMinute(
        seconds: Double, stage: RecordingClock.Stage, notice: String?
    ) {
        #expect(clock(seconds).stage == stage && clock(seconds).notice == notice)
    }

    @Test func saysWhichPartItIs() {
        #expect(clock(64).title == "1:04" && clock(3.999_999).title == "0:04")
        #expect(clock(4, part: 2).title == "Part 2 · 0:04")
        #expect(clock(276, part: 2).notice == "Part 3 in 0:24")
        #expect(clock(276, part: VoiceRecording.maximumParts).notice == "0:24 left")
    }
}

@MainActor
@Suite struct VoicePlaybackTests {
    let backend = FakeBackend()
    private let voice = FakeVoice()
    let first = voiceSource("a.m4a")
    let second = voiceSource("b.m4a")

    @Test func onlyOneIsPlayed() async {
        let model = await opened(backend, voice)
        await model.togglePlayback(of: first)
        #expect(model.isCurrent(first) && model.playback?.isPlaying == true)
        await model.togglePlayback(of: first)
        #expect(model.playback?.isPlaying == false)
        await model.togglePlayback(of: second)
        #expect(!model.isCurrent(first) && model.isCurrent(second))
        #expect(
            voice.log == [
                "open a.m4a", "play", "pause", "close", "open b.m4a", "play",
            ])
    }

    @Test(arguments: [true, false])
    func leavingForgetsTheSound(isPurge: Bool) async {
        let model = await opened(backend, voice)
        await model.togglePlayback(of: first)
        if isPurge { model.send(.phase(.background, at: .now)) } else { model.select("@2") }
        #expect(model.playback == nil && voice.log.last == "close")
    }

    @Test func soundThatIsReadAfterAPurgeIsDropped() async {
        let model = await opened(backend, voice)
        let hold = await backend.hold(.change("contents"))
        let play = Task { await model.togglePlayback(of: first) }
        await hold.reached()
        model.send(.phase(.background, at: .now))
        hold.release()
        await play.value
        #expect(model.playback == nil && voice.log.isEmpty)
    }

    @Test func endStartsOver() async {
        let model = await opened(backend, voice)
        await model.togglePlayback(of: first)
        model.seek(first, to: 9)
        #expect(voice.position == 5, "Not past the end")
        voice.paused?(true)
        #expect(model.playback?.isPlaying == false && voice.position == 0)
    }

    @Test func discardedRecordingStops() async {
        let model = await opened(backend, voice)
        await model.startRecording()
        await model.finishRecording()
        await model.togglePlayback(of: voiceSource("voice_1.m4a"))
        model.discardAttachment()
        #expect(model.playback == nil && voice.log.last == "close")
    }

    @Test func tapPlaysAVoiceMessageAndOpensAVideo() async {
        let model = await opened(backend, voice)
        await model.open(attachment(7, .voice(seconds: 3)))
        #expect(model.sheet == nil && model.playback?.isPlaying == true)
        var video = attachment(8, .video(seconds: 3))
        await model.open(video)
        #expect(model.sheet == .file(8) && model.playback == nil, "a.jpg is no video")
        video.file = MessageFile(
            id: 80, name: "a.MP4", size: 9, isOutgoing: false, transfer: .done, source: first)
        await model.open(video)
        #expect(model.sheet == .video(8))
    }
}

@MainActor
@Suite struct VoiceSpeedTests {
    let backend = FakeBackend()
    private let voice = FakeVoice()

    @Test func tapsGoThroughAllSpeedsAndBack() async {
        let model = await opened(backend, voice)
        await model.togglePlayback(of: voiceSource("a.m4a"))
        #expect(model.voiceSpeed == .normal && voice.rate == 1)
        var speeds: [VoiceSpeed] = []
        var rates: [Double] = []
        for _ in 0..<4 {
            model.cycleVoiceSpeed()
            speeds.append(model.voiceSpeed)
            rates.append(voice.rate)
        }
        #expect(speeds == [.faster, .double, .fastest, .normal] && rates == [1.5, 2, 2.5, 1])
        #expect(voice.log == ["open a.m4a", "play"], "It plays on")
    }

    @Test func speedStaysForTheNextMessageAndAfterAPurge() async {
        let model = await opened(backend, voice)
        model.cycleVoiceSpeed()
        voice.rate = 1
        await model.togglePlayback(of: voiceSource("a.m4a"))
        #expect(voice.rate == 1.5)
        model.send(.phase(.background, at: .now))
        await model.send(.phase(.active, at: .now))?.value
        voice.rate = 1
        await model.togglePlayback(of: voiceSource("b.m4a"))
        #expect(voice.rate == 1.5 && model.voiceSpeed == .faster)
    }
}

@MainActor
@Suite struct VoiceDownloadTests {
    let backend = FakeBackend()
    private let voice = FakeVoice()

    private func note(_ transfer: MessageFile.Transfer, again: Bool = false) -> Message {
        var note = attachment(7, .voice(seconds: 3), transfer)
        note.file?.isOfferedAgain = again
        return note
    }

    private func update(_ message: Message) -> ChatEvent {
        .updatedMessages([entry(conversation(1), message)])
    }

    /// The voice message was tapped, and the core has taken the order.
    private func tapped() async -> ShellModel {
        let model = await opened(backend, voice)
        #expect(await model.settle { model.thread?.isLoading == false })
        model.receive(.newMessages([entry(conversation(1), note(.offered))]))
        await backend.set(updated: entry(conversation(1), note(.waiting)))
        await model.open(note(.offered))
        #expect(model.message(7)?.file?.transfer == .waiting)
        return model
    }

    private func finish(_ model: ShellModel) async {
        model.receive(update(note(.done)))
        for _ in 0..<100 { await Task.yield() }
    }

    @Test func tappedMessagePlaysOnceItIsHere() async {
        let model = await tapped()
        #expect(model.pendingVoicePlay == 7)
        model.receive(update(note(.moving(0.5))))
        #expect(voice.log.isEmpty)
        model.receive(update(note(.done)))
        #expect(await model.settle { model.playback?.isPlaying == true })
        #expect(voice.log == ["open a.jpg", "play"] && model.pendingVoicePlay == nil)
        await finish(model)
        #expect(voice.log.count == 2, "A repeated event starts nothing")
    }

    /// The download can end before the core has answered the tap.
    @Test func finishedDownloadOvertakesTheAnswer() async {
        let model = await opened(backend, voice)
        #expect(await model.settle { model.thread?.isLoading == false })
        model.receive(.newMessages([entry(conversation(1), note(.offered))]))
        await backend.set(updated: entry(conversation(1), note(.waiting)))
        let hold = await backend.hold(.change("receive 70"))
        let tap = Task { await model.open(note(.offered)) }
        await hold.reached()
        await finish(model)
        hold.release()
        await tap.value
        #expect(voice.log == ["open a.jpg", "play"])
        #expect(model.message(7)?.file?.transfer == .done)
    }

    @Test func messageThatWasNotTappedStaysSilent() async {
        let model = await opened(backend, voice)
        await finish(model)
        #expect(voice.log.isEmpty)
    }

    enum Change: CaseIterable {
        case otherChat, cancel, recording, otherMessage, purge, deletion, takenBack, aborted
        case otherScreen, cover
    }

    @Test(arguments: Change.allCases)
    func changeOfMindKeepsItSilent(_ change: Change) async {
        let model = await tapped()
        switch change {
        case .otherChat:
            model.select("@2")
            model.select("@1")
        case .cancel:
            await backend.set(updated: entry(conversation(1), note(.offered)))
            await model.cancelTransfer(note(.waiting))
            #expect(model.message(7)?.file?.canReceive == true, "It can be tapped again")
        case .recording:
            await model.startRecording()
            model.cancelRecording()
        case .otherMessage: await model.togglePlayback(of: voiceSource("b.m4a"))
        case .purge:
            model.send(.phase(.background, at: .now))
            await model.send(.phase(.active, at: .now))?.value
        case .deletion: model.receive(.removedMessages([.gone(.contact(1), id: 7)]))
        case .takenBack: model.receive(update(note(.cancelled)))
        case .aborted:
            model.receive(update(note(.offered, again: true)))
            #expect(model.message(7)?.file?.canReceive == true, "It can be tapped again")
        case .otherScreen: model.sheet = .settings
        case .cover: model.send(.phase(.inactive, at: .now))
        }
        await finish(model)
        #expect(!voice.log.contains("open a.jpg") && model.pendingVoicePlay == nil)
    }

    @Test func refusedDownloadIsForgotten() async {
        let model = await opened(backend, voice)
        await backend.fail(.change("receive 70"), with: .network)
        await model.open(note(.offered))
        #expect(model.pendingVoicePlay == nil && model.alert != nil)
    }

    @Test func approvedServersStillPlayIt() async throws {
        let model = await opened(backend, voice)
        await backend.fail(.change("receive 70"), with: .unknownFileServers(["files.example"]))
        await model.open(note(.offered))
        #expect(model.pendingVoicePlay == nil, "The question may be declined")
        await backend.set(updated: entry(conversation(1), note(.waiting)))
        await model.receive(try #require(model.approval).message, approvesServers: true)
        model.receive(update(note(.done)))
        #expect(await model.settle { model.playback?.isPlaying == true })
    }

    @Test func lateInvitationKeepsTheDownload() async {
        let model = await tapped()
        model.receive(update(note(.offered)))
        #expect(model.message(7)?.file?.transfer == .waiting && model.pendingVoicePlay == 7)
        model.receive(update(note(.done)))
        #expect(await model.settle { model.playback?.isPlaying == true })
    }
}

@MainActor
@Suite struct CaptionTests {
    @Test func captionCanBeChangedAndRemoved() async {
        let backend = FakeBackend()
        let model = await opened(backend, FakeVoice())
        var photo = attachment(5, outgoing: true)
        photo.body = .attachment(.photo, caption: "old")
        photo.isEditable = true
        model.beginEditing(photo)
        #expect(await model.send("new"))
        model.beginEditing(photo)
        #expect(await model.send(""))
        #expect(await backend.calls.contains(.change("update @1 5 new")))
        #expect(await backend.calls.contains(.change("update @1 5 ")))
        photo.body = .attachment(.photo, caption: "")
        #expect(photo.editText.isEmpty)
        model.beginEditing(photo)
        #expect(await model.send("") && model.editTarget == nil, "Nothing to change")
    }

    @Test func failedConversionLeavesNoVideo() async {
        let backend = FakeBackend()
        let model = await opened(backend, FakeVoice())
        await model.attachVideo { _ in throw ChatFailure.unreadableFile }
        #expect(model.attachment == nil && !model.isStaging && model.alert != nil)
        #expect(await backend.calls.contains(.change("remove capture video.mp4")))
        await model.attachVideo { _ in VideoClip(frame: Data([1]), seconds: 3) }
        #expect(model.attachment?.preview != nil)
    }
}
