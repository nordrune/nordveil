// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

private let start = Date(timeIntervalSince1970: 1_000_000)
private let ann = CallPeer(contactID: 3, name: "Ann", canResume: true)
private let bo = CallPeer(contactID: 4, name: "Bo")
private let key = CallKey("a2V5")
private let offer = CallMachine.Session(
    description: SessionDescription(type: .offer, sdp: "offer"), candidates: [relay])
private let answer = CallMachine.Session(
    description: SessionDescription(type: .answer, sdp: "answer"), candidates: [])
private let relay = IceCandidate(
    candidate: "candidate:1 1 udp 1 192.0.2.1 5 typ relay", sdpMid: "0", sdpMLineIndex: 0)

private func packed(_ session: CallMachine.Session) -> CallSession {
    CallCodec.session(session.description, session.candidates)
}

private func ringing(
    _ peer: CallPeer = ann, media: CallMedia = .video, key: CallKey? = key, at date: Date = start,
    id: UUID = UUID()
) -> IncomingCall {
    IncomingCall(id: id, peer: peer, media: media, key: key, sentAt: date)
}

/// Drives the rules and remembers the time.
private struct Driver {
    var machine = CallMachine()
    var now = start

    @discardableResult
    mutating func callAsFunction(_ event: CallMachine.Event) -> [CallMachine.Effect] {
        machine.reduce(event, at: now)
    }

    var phase: ActiveCall.Phase? { machine.active?.phase }

    static func calling(_ peer: CallPeer = ann, _ media: CallMedia = .audio) -> Driver {
        var driver = Driver()
        driver(.start(UUID(), peer, media))
        driver(.prepared)
        return driver
    }

    static func outgoing(_ peer: CallPeer = ann, _ media: CallMedia = .audio) -> Driver {
        var driver = calling(peer, media)
        driver(.wire(.offer(contact: peer.contactID, packed(offer), key: key)))
        driver(.answered(answer))
        driver(.engine(.link(.connected)))
        return driver
    }

    static func incoming(_ peer: CallPeer = ann) -> Driver {
        var driver = Driver()
        let call = ringing(peer)
        driver(.wire(.invitation(call)))
        driver(.accept(call.id, withCamera: false))
        driver(.prepared)
        driver(.offered(offer))
        driver(.wire(.answer(contact: peer.contactID, packed(answer))))
        driver(.engine(.link(.connected)))
        return driver
    }
}

extension [CallMachine.Effect] {
    fileprivate var commands: [CallCommand] {
        compactMap { if case .send(_, let command) = $0 { command } else { nil } }
    }
    fileprivate func ends(with reason: CallEndReason) -> Bool {
        contains { if case .ended(_, reason) = $0 { true } else { false } }
    }
    fileprivate var stopsEngine: Bool {
        contains { if case .stopEngine = $0 { true } else { false } }
    }
}

@Suite struct OutgoingCallTests {
    @Test(arguments: [CallMedia.audio, .video])
    func goesFromInvitationToHangUp(media: CallMedia) {
        var call = Driver()
        #expect(
            call(.start(UUID(), ann, media)) == [.disarm(.farewell), .started, .prepare(media)])
        #expect(call.phase == .preparing)
        #expect(call.machine.active?.isCameraOn == (media == .video))

        #expect(
            call(.prepared) == [
                .send(3, .invite(CallType(media: media))), .arm(.answer, 180),
            ])
        #expect(call.phase == .calling)
        #expect(call.machine.active?.encryption == .unknown)

        #expect(
            call(.wire(.offer(contact: 3, packed(offer), key: key))) == [
                .disarm(.answer), .answer(offer, key), .arm(.connection, 60),
            ])
        #expect(call.phase == .connecting)
        #expect(call.machine.active?.encryption == .endToEnd)
        #expect(call(.answered(answer)) == [.send(3, .answer(packed(answer)))])

        call.now += 5
        #expect(
            call(.engine(.link(.connected))) == [
                .disarm(.connection), .connected, .send(3, .status(.connected)),
            ])
        #expect(call.phase == .connected)
        call.now += 65
        #expect(call.machine.active?.seconds(at: call.now) == 65)

        let effects = call(.hangUp)
        #expect(effects.commands == [.end])
        #expect(effects.stopsEngine && effects.ends(with: .hungUp))
        call.now += 60
        #expect(call.machine.active?.seconds(at: call.now) == 65, "the clock stops")
        call(.expired(.farewell))
        #expect(call.machine.active == nil)
    }

    @Test func hangingUpBeforeTheInvitationTellsNobody() {
        var call = Driver()
        call(.start(UUID(), ann, .audio))
        #expect(call(.hangUp).commands.isEmpty)
        #expect(call(.prepared).isEmpty, "a late microphone does not call anyone")
    }

    @Test func givesUpWhenNobodyAnswers() {
        var call = Driver.calling()
        let effects = call(.expired(.answer))
        #expect(effects.commands == [.end])
        #expect(effects.ends(with: .noAnswer))
        var connected = Driver.outgoing()
        #expect(connected(.expired(.answer)).isEmpty)
    }

    @Test func aRefusedInvitationLeavesTheCoreAlone() {
        var call = Driver.calling()
        let effects = call(.failed("Not allowed", wasInvite: true))
        #expect(effects.commands.isEmpty)
        #expect(call.phase == .ended(.failed("Not allowed")))
    }

    @Test func aFailedEngineIsReported() {
        var call = Driver.calling()
        call(.wire(.offer(contact: 3, packed(offer), key: key)))
        #expect(
            call(.failed("Broken", wasInvite: false)).commands == [.status(.failed), .end])
    }

    @Test func damagedSessionsEndTheCall() {
        let broken = CallSession(rtcSession: "?", rtcIceCandidates: "?")
        for session in [broken, packed(answer)] {
            var call = Driver.calling()
            #expect(call(.wire(.offer(contact: 3, session, key: key))).ends(with: .notConnected))
        }
    }

    @Test func onlyOneCallAtATime() {
        var call = Driver.outgoing()
        #expect(call(.start(UUID(), bo, .audio)).isEmpty)
        #expect(call.machine.active?.peer == ann)
    }

    @Test func ignoresTheOffersOfOthersAndSecondOnes() {
        var call = Driver.calling()
        #expect(call(.wire(.offer(contact: 4, packed(offer), key: key))).isEmpty)
        #expect(call.phase == .calling)
        call(.wire(.offer(contact: 3, packed(offer), key: key)))
        #expect(call(.wire(.offer(contact: 3, packed(offer), key: key))).isEmpty)
    }
}

@Suite struct UnencryptedCallTests {
    private func asked() -> Driver {
        var call = Driver.calling()
        #expect(
            call(.wire(.offer(contact: 3, packed(offer), key: nil))) == [
                .disarm(.answer), .arm(.connection, 60),
            ])
        return call
    }

    @Test func waitsForTheUserAndKeepsWhatArrives() {
        var call = asked()
        #expect(call.phase == .confirming)
        #expect(call.machine.active?.encryption == .transportOnly)
        let more = CallExtraInfo(rtcIceCandidates: CallCodec.pack([relay]))
        #expect(call(.wire(.extra(contact: 3, more))).isEmpty)
        let both = CallMachine.Session(
            description: offer.description, candidates: [relay, relay])
        #expect(call(.confirm(true)) == [.answer(both, nil), .arm(.connection, 60)])
        #expect(call(.confirm(true)).isEmpty)
    }

    @Test func refusingEndsIt() {
        var call = asked()
        #expect(call(.confirm(false)).commands == [.end])
    }

    @Test func noAnswerFromTheUserEndsItToo() {
        var call = asked()
        #expect(call(.expired(.connection)).ends(with: .notConnected))
    }

    @Test func anIncomingOneSaysSoBeforeItIsAccepted() {
        var call = Driver()
        let theirs = ringing(key: nil)
        call(.wire(.invitation(theirs)))
        #expect(call.machine.incoming.first?.isEncrypted == false)
        call(.accept(theirs.id, withCamera: false))
        #expect(call.machine.active?.encryption == .transportOnly)
        #expect(call(.prepared) == [.makeOffer(nil), .arm(.connection, 60)])
    }
}

@Suite struct IncomingCallTests {
    @Test(arguments: [true, false])
    func goesFromRingingToTheirHangUp(withCamera: Bool) {
        var call = Driver()
        let theirs = ringing()
        #expect(
            call(.wire(.invitation(theirs))) == [.ring(theirs), .arm(.ringing(theirs.id), 180)])
        #expect(call.machine.incoming == [theirs])

        #expect(
            call(.accept(theirs.id, withCamera: withCamera)) == [
                .disarm(.farewell), .disarm(.ringing(theirs.id)),
                .prepare(withCamera ? .video : .audio),
            ])
        #expect(call.machine.incoming.isEmpty)
        #expect(call.machine.active?.isCameraOn == withCamera)
        #expect(call(.prepared) == [.makeOffer(key), .arm(.connection, 60)])
        // Their app expects the kind of call it asked for.
        #expect(
            call(.offered(offer)).commands == [
                .offer(CallOffer(callType: CallType(media: .video), rtcSession: packed(offer)))
            ])
        #expect(call(.wire(.answer(contact: 3, packed(answer)))) == [.finish(answer)])
        #expect(call(.engine(.link(.connected))).contains(.connected))

        let effects = call(.wire(.ended(contact: 3)))
        #expect(effects.commands.isEmpty, "the core has ended it already")
        #expect(effects.stopsEngine && effects.ends(with: .remoteEnded))
    }

    @Test func decliningTellsOnlyTheCore() {
        var call = Driver()
        let theirs = ringing()
        call(.wire(.invitation(theirs)))
        #expect(
            call(.decline(theirs.id)) == [
                .disarm(.ringing(theirs.id)), .stopRinging(theirs.id, .hungUp), .send(3, .reject),
            ])
        #expect(call.machine.active == nil && call.machine.incoming.isEmpty)
        #expect(call(.wire(.invitation(theirs))).isEmpty, "the core repeats it until it knows")
    }

    @Test func stopsRingingWhenTheyGiveUpOrTimeRunsOut() {
        var call = Driver()
        let first = ringing()
        call(.wire(.invitation(first)))
        #expect(
            call(.wire(.ended(contact: 3))) == [
                .disarm(.ringing(first.id)), .stopRinging(first.id, .remoteEnded),
            ])
        let second = ringing()
        call(.wire(.invitation(second)))
        #expect(call(.expired(.ringing(second.id))) == [.stopRinging(second.id, .noAnswer)])
        #expect(call(.accept(second.id, withCamera: false)).isEmpty)
    }

    @Test func anOldInvitationRingsForTheRestOfItsTimeOrNotAtAll() {
        var call = Driver()
        let late = ringing(at: start - 100)
        #expect(call(.wire(.invitation(late))).last == .arm(.ringing(late.id), 80))
        #expect(call(.wire(.invitation(ringing(bo, at: start - 180)))).isEmpty)
        // A device whose clock runs ahead of theirs.
        let early = ringing(bo, at: start + 500)
        #expect(call(.wire(.invitation(early))).last == .arm(.ringing(early.id), 180))
    }

    @Test func neverConnectsWithoutAnAnswer() {
        var call = Driver()
        let theirs = ringing()
        call(.wire(.invitation(theirs)))
        call(.accept(theirs.id, withCamera: false))
        call(.prepared)
        call(.offered(offer))
        #expect(call(.expired(.connection)).commands == [.status(.failed), .end])
    }
}

@Suite struct CallCollisionTests {
    @Test func aSecondCallerWaitsAndCanBeTaken() {
        var call = Driver.outgoing()
        let first = call.machine.active!.id
        let theirs = ringing(bo)
        #expect(call(.wire(.invitation(theirs))).first == .ring(theirs))
        #expect(call.machine.active?.id == first)
        let effects = call(.accept(theirs.id, withCamera: false))
        #expect(effects.first == .stopEngine(first))
        #expect(effects.contains(.send(3, .end)))
        #expect(effects.last == .prepare(.audio))
        #expect(call.machine.active?.peer == bo)
    }

    @Test func decliningTheSecondKeepsTheFirst() {
        var call = Driver.outgoing()
        let theirs = ringing(bo)
        call(.wire(.invitation(theirs)))
        #expect(call(.decline(theirs.id)).commands == [.reject])
        #expect(call.phase == .connected)
    }

    /// The core has replaced our call with theirs, so an `end` from us would end theirs.
    @Test(arguments: [false, true])
    func theirsReplacesOursWithTheSameContact(isConnected: Bool) {
        var call = isConnected ? Driver.outgoing() : Driver.calling()
        let theirs = ringing()
        let effects = call(.wire(.invitation(theirs)))
        #expect(effects.commands.isEmpty)
        #expect(effects.ends(with: .replaced) && effects.contains(.ring(theirs)))
        #expect(!call(.accept(theirs.id, withCamera: false)).isEmpty)
        #expect(call.machine.active?.id == theirs.id)
    }

    @Test func callingSomeoneWhoIsCallingAnswersThem() {
        var call = Driver()
        let theirs = ringing(media: .audio)
        call(.wire(.invitation(theirs)))
        #expect(call(.start(UUID(), ann, .audio)).last == .prepare(.audio))
        #expect(call.machine.active?.id == theirs.id)
        #expect(call.machine.active?.direction == .incoming)
    }

    @Test func callingAgainReplacesTheOldRinging() {
        var call = Driver()
        let (first, second) = (ringing(), ringing())
        call(.wire(.invitation(first)))
        let effects = call(.wire(.invitation(second)))
        #expect(effects.contains(.stopRinging(first.id, .replaced)))
        #expect(call.machine.incoming == [second])
    }
}

@Suite struct CallConnectionTests {
    @Test func candidatesTravelBothWays() {
        var call = Driver.outgoing()
        let info = CallExtraInfo(rtcIceCandidates: CallCodec.pack([relay]))
        #expect(call(.engine(.candidates([relay]))).commands == [.extra(info)])
        #expect(call(.engine(.candidates([]))).isEmpty)
        #expect(call(.wire(.extra(contact: 3, info))) == [.addCandidates([relay])])
        #expect(call(.wire(.extra(contact: 4, info))).isEmpty)
        let broken = CallExtraInfo(rtcIceCandidates: "?")
        #expect(call(.wire(.extra(contact: 3, broken))).isEmpty)
        #expect(call.phase == .connected)
    }

    /// Only the side that made the first offer restarts.
    @Test func comesBackAfterAnInterruption() {
        var call = Driver.incoming()
        call.now += 10
        #expect(
            call(.engine(.link(.interrupted))) == [
                .arm(.reconnection, 30), .restart, .arm(.restart, 10),
            ])
        #expect(call.phase == .reconnecting)
        #expect(call(.engine(.link(.failed))).isEmpty)
        #expect(call(.expired(.restart)) == [.restart, .arm(.restart, 10)])
        let info = CallExtraInfo(
            rtcSession: CallCodec.pack(offer.description),
            rtcIceCandidates: CallCodec.pack(offer.candidates))
        #expect(call(.restarted(offer)).commands == [.extra(info)])
        #expect(call(.wire(.extra(contact: 3, info))) == [.applyRestart(offer)])
        #expect(
            call(.engine(.link(.connected))) == [.disarm(.reconnection), .disarm(.restart)])
        #expect(call.machine.active?.seconds(at: call.now) == 10, "the clock goes on")
        #expect(call(.expired(.restart)).isEmpty)

        var caller = Driver.outgoing()
        #expect(caller(.engine(.link(.interrupted))) == [.arm(.reconnection, 30)])
    }

    @Test func givesUpAfterAWhile() {
        var call = Driver.incoming()
        call(.engine(.link(.interrupted)))
        let effects = call(.expired(.reconnection))
        #expect(effects.commands == [.status(.disconnected), .end])
        #expect(effects.ends(with: .connectionLost))
    }

    @Test func anOlderAppCannotComeBackFromAFailure() {
        var call = Driver.incoming(bo)
        #expect(call(.engine(.link(.interrupted))) == [.arm(.reconnection, 30)])
        #expect(call(.engine(.link(.failed))).ends(with: .connectionLost))
    }

    @Test func aFailureBeforeTheFirstSoundEndsIt() {
        var call = Driver.calling()
        call(.wire(.offer(contact: 3, packed(offer), key: key)))
        #expect(call(.engine(.link(.failed))).commands == [.status(.failed), .end])
        #expect(call(.engine(.link(.connected))).isEmpty)
    }
}

@Suite struct CallControlTests {
    @Test func controlsReachTheEngineOnce() {
        var call = Driver.outgoing()
        #expect(call(.mute(true)) == [.setMuted(true)])
        #expect(call(.mute(true)).isEmpty)
        #expect(call(.flipCamera).isEmpty, "there is no camera to flip")
        #expect(call(.camera(true)) == [.setCamera(true)])
        #expect(call(.flipCamera) == [.flipCamera])
        #expect(call.machine.active?.usesFrontCamera == false)
        #expect(call.machine.active?.showsVideo == true)
        call(.engine(.cameraUnavailable))
        #expect(call.machine.active?.isCameraOn == false)
        #expect(call(.camera(true)) == [.setCamera(true)])
        call(.hangUp)
        #expect(call(.mute(false)).isEmpty)
    }

    @Test func routesComeFromTheEngine() {
        var call = Driver.outgoing()
        let speaker = CallRoute(id: "speaker", kind: .speaker, name: "Speaker")
        #expect(call(.route("speaker")).isEmpty)
        call(.engine(.routes([speaker], current: nil)))
        #expect(call(.route("speaker")) == [.select("speaker")])
        #expect(call.machine.active?.currentRoute == speaker)
    }

    @Test func showsWhatTheOtherSideSends() {
        var call = Driver.outgoing()
        #expect(call.machine.active?.showsVideo == false)
        call(.engine(.peer(.screen, true)))
        #expect(call.machine.active?.hasPeerVideo == true)
        call(.engine(.peer(.screen, false)))
        #expect(call.machine.active?.hasPeerVideo == false)
        call(.engine(.isRelayed(true)))
        #expect(call.machine.active?.privacyLabel == "End-to-end encrypted · Relayed")
        call(.engine(.isRelayed(false)))
        #expect(call.machine.active?.privacyLabel == "End-to-end encrypted · Direct")
    }

    @Test func aFinishedCallForgetsItsKey() {
        var call = Driver.outgoing()
        #expect(call.machine.active?.key == key)
        call(.hangUp)
        #expect(call.machine.active?.key == nil)
    }
}

@Suite struct MediaActivityTests {
    @Test func aSourceIsOffAfterThreeQuietSeconds() {
        var activity = MediaActivity()
        #expect(activity.update([:]).isEmpty)
        let first = activity.update([.camera: 10, .microphone: 0])
        #expect(first.map(\.0) == [.camera] && first.map(\.1) == [true])
        #expect(activity.update([.camera: 20]).isEmpty)
        #expect(activity.update([.camera: 20]).isEmpty)
        #expect(activity.update([.camera: 20]).isEmpty)
        let last = activity.update([.camera: 20])
        #expect(last.map(\.0) == [.camera] && last.map(\.1) == [false])
        #expect(activity.update([.camera: 20]).isEmpty)
        #expect(activity.update([.camera: 21]).map(\.1) == [true])
    }
}

@Suite struct CallLayoutTests {
    @Test(arguments: PreviewCorner.allCases)
    func thePreviewRestsInItsCorner(corner: PreviewCorner) {
        let (screen, picture) = (CGSize(width: 400, height: 800), CGSize(width: 100, height: 130))
        let center = corner.center(of: picture, in: screen, margin: 16)
        #expect(PreviewCorner.nearest(to: center, in: screen) == corner)
        let frame = CGRect(
            x: center.x - 50, y: center.y - 65, width: picture.width, height: picture.height)
        #expect(CGRect(origin: .zero, size: screen).insetBy(dx: 16, dy: 16).contains(frame))
    }

    @Test func thePreviewFollowsTheOrientation() {
        let tall = LayoutMetrics(width: 430, fullHeight: 932).callPreviewSize
        let wide = LayoutMetrics(width: 951, fullHeight: 669).callPreviewSize
        #expect(tall.height > tall.width)
        #expect(wide.width > wide.height)
        #expect(wide.height <= 160)
    }
}
