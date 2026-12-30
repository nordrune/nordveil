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
        _ = try await ChatClient(link: link).update(video, in: .contact(3), text: "look again")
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
private final class FakeVoice: VoiceRecorder, VoicePlayer {
    var log: [String] = []
    var seconds = 2.4
    var permission: Hold?
    var refusal: VoiceFailure?
    /// Off for a recorder that starts although it was cancelled meanwhile.
    var noticesCancel = true
    private var order = 0
    var ended: (@MainActor () -> Void)?
    var paused: (@MainActor (Bool) -> Void)?
    var duration = 5.0
    var position = 0.0
    var rate = 1.0

    var tools: VoiceTools { VoiceTools(recorder: self, player: self) }

    func start(
        into file: URL, limit: Int, ended: @escaping @MainActor () -> Void
    ) async throws {
        order += 1
        let order = order
        await permission?.pass()
        if noticesCancel, order != self.order { throw CancellationError() }
        if let refusal { throw refusal }
        self.ended = ended
        log.append("record")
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
        voice.ended?()
        #expect(await model.settle { model.attachment != nil })
        #expect(voice.log == ["record", "finish"])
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
        #expect(model.voiceSpeed.label == "1x" && voice.rate == 1)
        var labels: [String] = []
        var rates: [Double] = []
        for _ in 0..<4 {
            model.cycleVoiceSpeed()
            labels.append(model.voiceSpeed.label)
            rates.append(voice.rate)
        }
        #expect(labels == ["1.5x", "2x", "2.5x", "1x"] && rates == [1.5, 2, 2.5, 1])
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
