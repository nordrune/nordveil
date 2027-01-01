// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

@MainActor
private final class FakeEngine: CallEngine {
    private(set) var log: [String] = []
    private(set) var setups: [CallSetup] = []
    private(set) var hasOpened = false
    var report: (@MainActor (CallEngineEvent) -> Void)?
    var problem: (any Error)?
    var hold: Hold?
    var candidates = [
        IceCandidate(candidate: "a typ host", sdpMid: nil, sdpMLineIndex: nil),
        IceCandidate(candidate: "a typ relay", sdpMid: nil, sdpMLineIndex: nil),
    ]

    func prepare(
        _ id: UUID, media: CallMedia, usesSystem: Bool,
        report: @escaping @MainActor (CallEngineEvent) -> Void
    ) async throws {
        log.append("prepare \(media.rawValue)\(usesSystem ? " system" : "")")
        self.report = report
        if let hold { await hold.pass() }
        hasOpened = true
        if let problem { throw problem }
    }
    func makeOffer(_ id: UUID, setup: CallSetup) async throws -> CallSessionData {
        log.append("offer")
        setups.append(setup)
        return (SessionDescription(type: .offer, sdp: "o"), candidates)
    }
    func answer(
        _ id: UUID, offer: SessionDescription, candidates: [IceCandidate], setup: CallSetup
    ) async throws -> CallSessionData {
        log.append("answer \(offer.sdp)")
        setups.append(setup)
        return (SessionDescription(type: .answer, sdp: "a"), self.candidates)
    }
    func finish(
        _ id: UUID, answer: SessionDescription, candidates: [IceCandidate]
    ) async throws { log.append("finish \(answer.sdp)") }
    func add(_ id: UUID, candidates: [IceCandidate]) async throws {
        log.append("add \(candidates.count)")
    }
    func restart(_ id: UUID) async throws -> CallSessionData? { nil }
    func applyRestart(
        _ id: UUID, _ description: SessionDescription, candidates: [IceCandidate]
    ) async throws -> CallSessionData? { nil }
    func setMuted(_ id: UUID, _ isMuted: Bool) { log.append("mute \(isMuted)") }
    func setCamera(_ id: UUID, _ isOn: Bool) { log.append("camera \(isOn)") }
    func flipCamera(_ id: UUID, toFront isFront: Bool) {
        log.append(isFront ? "front" : "back")
    }
    func select(_ id: UUID, route: CallRoute.ID) { log.append("route \(route)") }
    func stop(_ id: UUID) { log.append("stop") }
}

@MainActor
private final class FakeSystem: CallSystem, CallRinger {
    var perform: (@MainActor (CallSystemAction) -> Bool)?
    var isAllowed = true
    var accepts = true
    var storefront: Hold?
    var hold: Hold?
    private(set) var log: [String] = []

    var isAvailable: Bool {
        get async {
            if let storefront { await storefront.pass() }
            return isAllowed
        }
    }

    func ring(_ call: IncomingCall, name: String?) async -> Bool {
        log.append("ring \(name ?? "-")")
        if let hold { await hold.pass() }
        return accepts
    }
    func start(_ id: UUID, contact: Int64, name: String?, media: CallMedia) async -> Bool {
        log.append("start \(name ?? "-")")
        if let hold { await hold.pass() }
        return accepts
    }
    func request(_ action: CallSystemAction) async -> Bool {
        log.append("request")
        if accepts { _ = perform?(action) }
        return accepts
    }
    func didConnect(_ id: UUID) { log.append("connected") }
    func didEnd(_ id: UUID, reason: CallEndReason) { log.append("ended \(reason)") }
    func startRinging() { log.append("bell") }
    func stopRinging() { log.append("silence") }
}

/// Sleeps until the test says so.
private actor Alarm {
    private var waiting: [(TimeInterval, CheckedContinuation<Void, Never>)] = []

    func sleep(_ seconds: TimeInterval) async {
        await withCheckedContinuation { waiting.append((seconds, $0)) }
    }
    func ring(_ seconds: TimeInterval) async {
        for _ in 0..<5_000 where !waiting.contains(where: { $0.0 == seconds }) {
            // sleep-ok: bounded poll for a timer that may never be armed
            try? await Task.sleep(for: .milliseconds(1))
        }
        waiting.filter { $0.0 == seconds }.forEach { $0.1.resume() }
        waiting.removeAll { $0.0 == seconds }
    }
    deinit { waiting.forEach { $0.1.resume() } }
}

private let chat = Conversation(ref: .contact(3), name: "Ann")
private let session = CallCodec.session(SessionDescription(type: .offer, sdp: "theirs"), [])

@MainActor
private struct Stage {
    let backend = FakeBackend(conversations: [chat])
    let engine = FakeEngine()
    let system = FakeSystem()
    let alarm = Alarm()
    let center: CallCenter

    init(system usesSystem: Bool = false, hidesAddress: Bool = true) async {
        var settings = CallSettings()
        settings.usesSystem = usesSystem
        settings.hidesAddress = hidesAddress
        await backend.set(callOptions: settings)
        center = CallCenter(
            backend: backend, engine: engine, system: system, ringer: system,
            sleep: { [alarm] in await alarm.sleep($0) })
        await center.refresh()
    }

    func settle(_ condition: () -> Bool) async -> Bool {
        // sleep-ok: bounded poll for a state that may never come
        for _ in 0..<5_000 where !condition() { try? await Task.sleep(for: .milliseconds(1)) }
        return condition()
    }
    func phase(_ phase: ActiveCall.Phase) async -> Bool {
        await settle { center.active?.phase == phase }
    }
    func sent(_ name: String) async -> Bool { await backend.logged(.change("call \(name)")) }

    func ring(
        _ contact: Int64 = 3, media: CallMedia = .video, isSilenced: Bool = false
    ) -> IncomingCall {
        let call = IncomingCall(
            id: UUID(), peer: CallPeer(contactID: contact, name: "Ann"), media: media,
            key: CallKey("k"), sentAt: .now)
        center.receive(.invitation(call), isSilenced: isSilenced)
        return call
    }

    func connect() async {
        center.start(chat, media: .audio)
        #expect(await sent("invite 3"))
        center.receive(.offer(contact: 3, session, key: CallKey("k")), isSilenced: false)
        #expect(await sent("answer 3"))
        engine.report?(.link(.connected))
    }
}

@MainActor
@Suite struct CallCenterTests {
    @Test func makesACallFromEndToEnd() async {
        let stage = await Stage()
        var idleCount = 0
        stage.center.didBecomeIdle = { idleCount += 1 }
        await stage.connect()
        #expect(await stage.phase(.connected))
        #expect(stage.center.isAudible && stage.center.needsCore)
        #expect(stage.engine.log == ["prepare audio", "answer theirs"])
        #expect(stage.engine.setups.first?.key == CallKey("k"))
        stage.center.setMuted(true)
        #expect(stage.engine.log.last == "mute true")

        stage.center.hangUp()
        #expect(stage.engine.log.last == "stop", "at once, whatever else is going on")
        #expect(stage.center.needsCore, "the other side has not been told yet")
        #expect(await stage.sent("end 3"))
        #expect(await stage.settle { idleCount > 0 })
        #expect(!stage.center.needsCore)
        await stage.alarm.ring(CallMachine.farewellTime)
        #expect(await stage.settle { stage.center.active == nil })
        #expect(
            await stage.backend.callCommands.map(\.command.name)
                == ["invite", "answer", "status connected", "end"])
        #expect(!stage.system.log.contains { $0.hasPrefix("start") })
    }

    @Test func answersACall() async {
        let stage = await Stage()
        let call = stage.ring()
        #expect(stage.center.incoming == [call])
        #expect(stage.system.log == ["bell"])
        stage.center.accept(call.id, withCamera: false)
        #expect(stage.system.log.last == "silence")
        #expect(await stage.sent("offer 3"))
        let answer = CallCodec.session(SessionDescription(type: .answer, sdp: "theirs"), [])
        stage.center.receive(.answer(contact: 3, answer), isSilenced: false)
        #expect(await stage.settle { stage.engine.log.last == "finish theirs" })
    }

    /// The last guard before an address leaves this device.
    @Test(arguments: [true, false])
    func onlyRelaysAreNamedWhileTheAddressIsHidden(isHidden: Bool) async throws {
        let stage = await Stage(hidesAddress: isHidden)
        await stage.connect()
        #expect(stage.engine.setups.first?.relaysOnly == isHidden)
        stage.engine.report?(.candidates(stage.engine.candidates))
        #expect(await stage.sent("extra 3"))
        for (_, command) in await stage.backend.callCommands {
            let packed: String? =
                switch command {
                case .answer(let session): session.rtcIceCandidates
                case .extra(let info): info.rtcIceCandidates
                default: nil
                }
            guard let packed else { continue }
            let candidates = try #require(CallCodec.unpack(packed, as: [IceCandidate].self))
            #expect(candidates.count == (isHidden ? 1 : 2))
            #expect(candidates.allSatisfy { $0.isRelayed } == isHidden)
        }
    }

    @Test func neverCallsWithoutItsSettings() async {
        let backend = FakeBackend()
        await backend.fail(.change("call settings"), with: .network)
        let engine = FakeEngine()
        let system = FakeSystem()
        system.isAllowed = false
        let center = CallCenter(
            backend: backend, engine: engine, system: system, ringer: system)
        await center.refresh()
        center.start(chat, media: .audio)
        // sleep-ok: bounded poll for a call that may never end
        for _ in 0..<5_000 where center.isInCall { try? await Task.sleep(for: .milliseconds(1)) }
        #expect(center.active?.phase == .ended(.failed(ChatFailure.network.message)))
        #expect(engine.log == ["stop"])
    }

    @Test func hangingUpWhileTheMicrophoneOpensCallsNobody() async {
        let stage = await Stage()
        let hold = Hold()
        stage.engine.hold = hold
        stage.center.start(chat, media: .video)
        await hold.reached()
        stage.center.hangUp()
        #expect(stage.engine.log == ["prepare video", "stop"])
        hold.release()
        #expect(await stage.settle { stage.engine.hasOpened })
        #expect(!stage.center.needsCore, "no command is on its way")
        #expect(await stage.backend.callCommands.isEmpty)
    }

    @Test func turningTheCameraOffWhileTheEngineOpensKeepsItOff() async {
        let stage = await Stage()
        let hold = Hold()
        stage.engine.hold = hold
        stage.center.start(chat, media: .video)
        await hold.reached()
        stage.center.setCamera(false)
        stage.engine.report?(.cameraUnavailable)
        hold.release()
        #expect(await stage.phase(.calling))
        #expect(stage.engine.log == ["prepare video", "camera false", "camera false"])
    }

    /// iOS may suspend the app as soon as the sound is over.
    @Test func theAppIsToldBeforeTheSoundOfACallStops() async {
        let stage = await Stage()
        await stage.connect()
        var logs: [[String]] = []
        stage.center.willStopSound = {
            #expect(!stage.center.isAudible)
            logs.append(stage.engine.log)
        }
        stage.center.hangUp()
        #expect(logs == [["prepare audio", "answer theirs"]])
        #expect(stage.engine.log.last == "stop")
    }

    @Test func aRefusalIsShown() async {
        let stage = await Stage()
        await stage.backend.fail(.change("call invite 3"), with: .featureNotAllowed)
        stage.center.start(chat, media: .audio)
        #expect(await stage.phase(.ended(.failed(ChatFailure.featureNotAllowed.message))))
        #expect(await stage.backend.callCommands.map(\.command.name) == ["invite"])
    }

    @Test func nobodyAnswers() async {
        let stage = await Stage()
        stage.center.start(chat, media: .audio)
        #expect(await stage.phase(.calling))
        await stage.alarm.ring(IncomingCall.ringTime)
        #expect(await stage.phase(.ended(.noAnswer)))
    }

    @Test func turnedOffNothingRingsOrCalls() async {
        let stage = await Stage()
        _ = stage.ring(isSilenced: true)
        #expect(stage.center.incoming.isEmpty)
        let call = stage.ring()
        stage.center.isEnabled = false
        #expect(stage.center.incoming.isEmpty)
        #expect(await stage.sent("reject 3"))
        #expect(!stage.center.canCall(chat))
        stage.center.receive(.invitation(call), isSilenced: false)
        _ = stage.ring(4)
        #expect(stage.center.incoming.isEmpty)
    }

    @Test func aCallThatRangTooLongInTheBackgroundIsMissed() async {
        let stage = await Stage()
        await stage.connect()
        _ = stage.ring(4)
        stage.center.giveUp()
        #expect(stage.center.incoming.isEmpty && !stage.center.isInCall)
        #expect(await stage.sent("end 3"))
        #expect(await !stage.backend.calls.contains(.change("call reject 4")))
    }

    @Test func ringsForWhatArrivedWhileTheAppWasClosed() async {
        let stage = await Stage()
        let call = IncomingCall(
            id: UUID(), peer: CallPeer(contactID: 9, name: "Cy"), media: .audio, key: nil,
            sentAt: .now)
        await stage.backend.set(ringing: [call])
        await stage.center.refresh()
        await stage.center.refresh()
        #expect(stage.center.incoming == [call])
        #expect(stage.system.log == ["bell"])
    }

    @Test func onlyContactsWhoAllowItCanBeCalled() async {
        let stage = await Stage()
        #expect(stage.center.canCall(chat))
        for other in [
            Conversation(ref: .group(1), name: "g"), Conversation(ref: .notes(1), name: "n"),
            Conversation(ref: .contact(1), name: "c", canCall: false),
            Conversation(ref: .contact(1), name: "c", status: .connecting),
        ] {
            #expect(!stage.center.canCall(other))
            stage.center.start(other, media: .audio)
            #expect(stage.center.active == nil)
        }
    }
}

@MainActor
@Suite struct SystemCallTests {
    @Test func theSystemAnswersAndEnds() async {
        let stage = await Stage(system: true)
        let call = stage.ring()
        #expect(await stage.settle { stage.system.log == ["ring -"] })
        stage.center.accept(call.id, withCamera: false)
        #expect(await stage.settle { stage.center.isInCall })
        #expect(stage.center.active?.isCameraOn == false, "what the user chose in the app")
        #expect(await stage.sent("offer 3"))
        #expect(stage.engine.log.first == "prepare audio system")
        stage.engine.report?(.link(.connected))
        #expect(stage.system.log.contains("connected"))
        #expect(stage.system.perform?(.mute(call.id, true)) == true)
        #expect(stage.center.active?.isMuted == true)
        #expect(stage.system.perform?(.end(call.id)) == true)
        #expect(stage.system.perform?(.answer(call.id)) == false, "it is over")
        #expect(stage.center.active?.phase == .ended(.hungUp))
        #expect(stage.system.log.last == "ended hungUp")
        #expect(!stage.system.log.contains("bell"))
    }

    @Test func aRefusedRequestStillWorksInTheApp() async {
        let stage = await Stage(system: true)
        stage.system.accepts = false
        stage.center.start(chat, media: .audio)
        #expect(await stage.phase(.calling))
        #expect(stage.engine.log == ["prepare audio"], "the system would never turn the sound on")
        stage.center.hangUp()
        #expect(await stage.phase(.ended(.hungUp)))
        #expect(stage.system.log == ["silence", "start -"])
    }

    @Test func aRefusedAnswerGoesOnWithoutTheSystem() async {
        let stage = await Stage(system: true)
        let call = stage.ring()
        #expect(await stage.settle { stage.system.log == ["ring -"] })
        stage.system.accepts = false
        stage.center.accept(call.id, withCamera: false)
        #expect(await stage.sent("offer 3"))
        #expect(stage.engine.log.first == "prepare audio")
    }

    @Test func ringsInTheAppWhereTheSystemMustNot() async {
        let stage = await Stage(system: true)
        stage.system.isAllowed = false
        let call = stage.ring()
        #expect(await stage.settle { stage.system.log == ["bell"] })
        #expect(stage.center.ringingHere == [call])
    }

    /// Even telling the system about the end of a call would use it.
    @Test(arguments: [true, false])
    func theSystemHearsNothingBeforeItIsAllowed(isAnswered: Bool) async {
        let stage = await Stage(system: true)
        let storefront = Hold()
        stage.system.isAllowed = false
        stage.system.storefront = storefront
        _ = stage.ring()
        await storefront.reached()
        if isAnswered {
            stage.center.start(chat, media: .audio)
            #expect(await stage.sent("offer 3"))
            #expect(stage.engine.log.first == "prepare audio")
        } else {
            stage.center.receive(.ended(contact: 3), isSilenced: false)
        }
        storefront.release()
        _ = stage.ring(4)
        #expect(await stage.settle { stage.system.log.last == "bell" })
        #expect(stage.system.log == ["silence", "bell"])
    }

    @Test(arguments: [true, false])
    func aRingThatComesTooLateIsTakenBack(isAnswered: Bool) async {
        let stage = await Stage(system: true)
        let hold = Hold()
        stage.system.hold = hold
        let call = stage.ring()
        await hold.reached()
        #expect(stage.center.ringingHere.isEmpty)
        if isAnswered {
            stage.center.start(chat, media: .audio)
            #expect(await stage.sent("offer 3"))
        } else {
            stage.center.receive(.ended(contact: 3), isSilenced: false)
        }
        hold.release()
        #expect(await stage.settle { stage.system.log.last == "ended remoteEnded" })
        #expect(stage.system.log == ["ring -", "silence", "ended remoteEnded"])
        #expect(stage.center.isInCall == isAnswered)
        guard isAnswered else { return }
        #expect(stage.engine.log.first == "prepare audio", "the sound is not the system's")
        stage.engine.report?(.link(.connected))
        #expect(stage.center.active?.id == call.id && stage.center.isAudible)
        #expect(!stage.system.log.contains("connected"))
    }

    /// The system can pass on an answer before it says that it rings.
    @Test func anEarlyAnswerOfTheSystemKeepsItsCall() async {
        let stage = await Stage(system: true)
        let hold = Hold()
        stage.system.hold = hold
        let call = stage.ring()
        await hold.reached()
        #expect(stage.system.perform?(.answer(call.id)) == true)
        hold.release()
        #expect(await stage.sent("offer 3"))
        #expect(stage.engine.log.first == "prepare video system")
        stage.engine.report?(.link(.connected))
        #expect(stage.system.log == ["ring -", "silence", "connected"])
    }

    /// Otherwise the system goes on ringing, and never turns the sound on.
    @Test func callingSomeoneWhoRingsAnswersThroughTheSystem() async {
        let stage = await Stage(system: true)
        let call = stage.ring()
        #expect(await stage.settle { stage.system.log == ["ring -"] })
        stage.center.start(chat, media: .audio)
        #expect(await stage.sent("offer 3"))
        #expect(stage.center.active?.id == call.id)
        #expect(stage.center.active?.isCameraOn == false)
        #expect(stage.system.log == ["ring -", "request", "silence"])
        #expect(stage.engine.log.first == "prepare audio system")
    }

    @Test func controlsCountBeforeTheEngineKnowsTheCall() async {
        let stage = await Stage(system: true)
        let hold = Hold()
        stage.system.hold = hold
        stage.center.start(chat, media: .audio)
        await hold.reached()
        stage.center.setMuted(true)
        stage.center.setCamera(true)
        stage.center.flipCamera()
        let early = stage.engine.log.count
        hold.release()
        #expect(await stage.phase(.calling))
        #expect(
            stage.engine.log.dropFirst(early) == ["prepare video system", "mute true", "back"])
    }

    @Test func hangingUpBeforeTheSystemKnowsTheCallOpensNothing() async {
        let stage = await Stage(system: true)
        let hold = Hold()
        stage.system.hold = hold
        stage.center.start(chat, media: .audio)
        await hold.reached()
        stage.center.hangUp()
        hold.release()
        #expect(await stage.settle { stage.system.log.last == "ended hungUp" })
        #expect(stage.engine.log == ["stop"])
    }

    @Test func aResetEndsEverything() async {
        let stage = await Stage(system: true)
        await stage.connect()
        _ = stage.ring(4)
        _ = stage.system.perform?(.reset)
        #expect(!stage.center.isInCall && stage.center.incoming.isEmpty)
    }

    /// The system keeps what it is told outside the app lock.
    @Test func theSystemLearnsANameOnlyWhenItMay() async {
        let stage = await Stage(system: true)
        let model = ShellModel(backend: stage.backend, calls: stage.center)
        _ = stage.ring()
        #expect(await stage.settle { stage.system.log == ["ring -"] })
        await model.send(.phase(.active, at: .now))?.value
        _ = stage.ring(4)
        #expect(await stage.settle { stage.system.log.last == "ring Ann" })
    }
}

@MainActor
@Suite struct ShellCallTests {
    private func open(_ stage: Stage) async -> ShellModel {
        let model = ShellModel(backend: stage.backend, calls: stage.center)
        await model.send(.phase(.active, at: .now))?.value
        model.select(chat.id)
        return model
    }

    @Test func callsTheOpenChatAndMakesRoom() async {
        let stage = await Stage()
        let model = await open(stage)
        #expect(model.callableChat?.id == chat.id)
        model.startCall(.audio)
        #expect(stage.center.active?.peer.name == "Ann")
        #expect(model.callableChat == nil)
        model.startCall(.audio)
        #expect(await stage.sent("invite 3"))
        await model.startRecording()
        #expect(model.recording == nil)
    }

    /// The core reports on all profiles, and a purge must not end a call.
    @Test func callsReachTheCenterInAnyState() async {
        let stage = await Stage()
        let model = await open(stage)
        model.sheet = .settings
        model.receive(
            CoreEvent(
                json: CallFixture.event(
                    "callInvitation",
                    [
                        "callInvitation": CallFixture.invitationRecord(
                            at: Date.now.formatted(.iso8601), user: ["userId": 77])
                    ])))
        #expect(stage.center.incoming.count == 1)
        stage.center.accept(stage.center.incoming[0].id, withCamera: false)
        #expect(model.sheet == nil)
        model.send(.phase(.background, at: .now))
        #expect(model.conversations.isEmpty)
        #expect(stage.center.isInCall)
        model.showErasedStore()
        #expect(!stage.center.isInCall)
    }

    @Test func aLockedAppNeverTurnsTheCameraOn() async {
        let stage = await Stage()
        let model = ShellModel(
            backend: stage.backend, requiresAuthentication: true, calls: stage.center)
        #expect(model.gate.isLocked)
        let call = stage.ring()
        stage.center.accept(call.id, withCamera: true)
        #expect(stage.center.active?.isCameraOn == false)
        stage.center.setCamera(true)
        #expect(stage.center.active?.isCameraOn == false)
    }

    /// The system can answer before the app is active again, which is when the gate locks.
    @Test(arguments: [(LockDelay.minute, 0, true), (.minute, 90, false), (.immediately, 0, false)])
    func answeringFromTheBackgroundRespectsTheLock(
        delay: LockDelay, away: Int, allowsCamera: Bool
    ) async {
        let stage = await Stage(system: true)
        let model = ShellModel(
            backend: stage.backend, requiresAuthentication: true, calls: stage.center)
        await model.send(.phase(.active, at: .now))?.value
        model.send(.lockDelayChanged(delay))
        #expect(model.gate.showsContent)
        model.send(.phase(.background, at: .now - .seconds(away)))
        let call = stage.ring()
        #expect(await stage.settle { stage.system.log.last?.hasPrefix("ring") == true })
        #expect(stage.system.perform?(.answer(call.id)) == true)
        #expect(stage.center.active?.isCameraOn == allowsCamera)
        stage.center.setCamera(true)
        #expect(stage.center.active?.isCameraOn == allowsCamera)
    }

    @Test func settingsAreReadAndSaved() async {
        let stage = await Stage()
        let model = await open(stage)
        model.sheet = .settings
        await model.loadCallSettings()
        var settings = model.content.callSettings ?? CallSettings()
        #expect(settings.hidesAddress)
        settings.hidesAddress = false
        #expect(await model.set(settings))
        #expect(stage.center.settings?.hidesAddress == false)
        #expect(await stage.backend.logged(.change("call settings")))
    }
}
