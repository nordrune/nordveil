// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

public enum CallEndReason: Equatable, Sendable {
    case hungUp
    case remoteEnded
    case noAnswer
    /// It never connected.
    case notConnected
    /// It was connected, and did not come back.
    case connectionLost
    /// Both called each other, or they called again. The core keeps only the newer call.
    case replaced
    case failed(String)

    public var label: String {
        switch self {
        case .hungUp, .remoteEnded: "Call ended"
        case .noAnswer: "No answer"
        case .notConnected: "Could not connect"
        case .connectionLost: "Connection lost"
        case .replaced: "They called again"
        case .failed(let reason): reason
        }
    }
}

/// The one call the user is in.
public struct ActiveCall: Identifiable, Equatable, Sendable {
    public enum Direction: Equatable, Sendable {
        case outgoing
        case incoming
    }

    public enum Phase: Equatable, Sendable {
        /// The microphone and the camera are being opened.
        case preparing
        /// The invitation is on its way or rings.
        case calling
        /// They accepted without end-to-end encryption, and the user has to decide.
        case confirming
        case connecting
        case connected
        case reconnecting
        case ended(CallEndReason)
    }

    public enum Encryption: Equatable, Sendable {
        case unknown
        case endToEnd
        /// Only between the two devices' WebRTC, which upstream calls not encrypted.
        case transportOnly
    }

    public let id: UUID
    public let peer: CallPeer
    public let direction: Direction
    /// What the call was started with. The camera can change later.
    public let media: CallMedia
    public internal(set) var phase = Phase.preparing
    public internal(set) var encryption = Encryption.unknown
    public internal(set) var isMuted = false
    public internal(set) var isCameraOn: Bool
    public internal(set) var usesFrontCamera = true
    public internal(set) var peerSources: Set<CallSource> = []
    public internal(set) var routes: [CallRoute] = []
    public internal(set) var route: CallRoute.ID?
    /// Nil until the engine knows the path.
    public internal(set) var isRelayed: Bool?
    public internal(set) var connectedAt: Date?
    public internal(set) var endedAt: Date?

    /// The core has a call that has to be ended.
    var isInCore: Bool
    var key: CallKey?
    /// Waits for the user's word.
    var heldOffer: CallMachine.Session?
    var heldCandidates: [IceCandidate] = []

    init(
        id: UUID, peer: CallPeer, direction: Direction, media: CallMedia, isCameraOn: Bool,
        isInCore: Bool, key: CallKey? = nil
    ) {
        self.id = id
        self.peer = peer
        self.direction = direction
        self.media = media
        self.isCameraOn = isCameraOn
        self.isInCore = isInCore
        self.key = key
    }

    public var isOver: Bool { if case .ended = phase { true } else { false } }
    /// Sound goes both ways, so iOS keeps the app running in the background.
    public var isAudible: Bool { phase == .connected || phase == .reconnecting }
    public var hasPeerVideo: Bool {
        peerSources.contains(.camera) || peerSources.contains(.screen)
    }
    public var showsVideo: Bool { !isOver && (isCameraOn || hasPeerVideo) }
    public var currentRoute: CallRoute? { routes.first { $0.id == route } }

    public func seconds(at now: Date) -> Int {
        connectedAt.map { max(0, Int((endedAt ?? now).timeIntervalSince($0))) } ?? 0
    }

    public var statusLabel: String {
        switch phase {
        case .preparing: direction == .outgoing ? "Starting" : "Connecting"
        case .calling: "Calling"
        case .confirming: "Not end-to-end encrypted"
        case .connecting: "Connecting"
        case .connected: "Connected"
        case .reconnecting: "Reconnecting"
        case .ended(let reason): reason.label
        }
    }

    public var privacyLabel: String? {
        let path = isRelayed.map { $0 ? "Relayed" : "Direct" }
        return switch encryption {
        case .unknown: nil
        case .endToEnd: ["End-to-end encrypted", path].compactMap(\.self).joined(separator: " · ")
        case .transportOnly:
            ["Not end-to-end encrypted", path].compactMap(\.self).joined(separator: " · ")
        }
    }
}

public enum CallTimer: Hashable, Sendable {
    /// An incoming call rings.
    case ringing(UUID)
    /// The other side has not accepted.
    case answer
    case connection
    case reconnection
    case restart
    /// The end stays readable for a moment.
    case farewell
}

/// All rules of a call, without time, sound, or a network. `CallCenter` carries out the effects.
public struct CallMachine: Equatable, Sendable {
    static let connectionTime: TimeInterval = 60
    /// Both as in upstream's app.
    static let reconnectionTime: TimeInterval = 30
    static let restartInterval: TimeInterval = 10
    static let farewellTime: TimeInterval = 2

    struct Session: Equatable, Sendable {
        let description: SessionDescription
        let candidates: [IceCandidate]
    }

    enum Event: Equatable, Sendable {
        case start(UUID, CallPeer, CallMedia)
        case accept(UUID, withCamera: Bool)
        case decline(UUID)
        case hangUp
        case confirm(Bool)
        case mute(Bool)
        case camera(Bool)
        case flipCamera
        case route(CallRoute.ID)

        case wire(CallEvent)

        case prepared
        case offered(Session)
        case answered(Session)
        case restarted(Session)
        case engine(CallEngineEvent)
        /// The engine or the core refused a step that the call cannot go on without.
        case failed(String, wasInvite: Bool)
        case expired(CallTimer)
    }

    enum Effect: Equatable, Sendable {
        case ring(IncomingCall)
        case stopRinging(UUID, CallEndReason)
        case started
        case connected
        case ended(UUID, CallEndReason)

        case prepare(CallMedia)
        case makeOffer(CallKey?)
        case answer(Session, CallKey?)
        case finish(Session)
        case addCandidates([IceCandidate])
        case restart
        case applyRestart(Session)
        case setMuted(Bool)
        case setCamera(Bool)
        case flipCamera
        case select(CallRoute.ID)
        case stopEngine(UUID)

        case send(Int64, CallCommand)
        case arm(CallTimer, TimeInterval)
        case disarm(CallTimer)
    }

    private(set) var active: ActiveCall?
    /// Rings, or waits beside the active call. Oldest first.
    private(set) var incoming: [IncomingCall] = []
    /// The core repeats an invitation until it has our answer.
    private var known: Set<UUID> = []

    private var isIdle: Bool { active?.isOver ?? true }

    mutating func reduce(_ event: Event, at now: Date) -> [Effect] {
        switch event {
        case .start(let id, let peer, let media): start(id, peer, media, at: now)
        case .accept(let id, let withCamera): accept(id, withCamera: withCamera, at: now)
        case .decline(let id): decline(id)
        case .hangUp: end(.hungUp, at: now)
        case .confirm(let goesOn): confirm(goesOn, at: now)
        case .wire(let event): receive(event, at: now)
        case .engine(let event): engine(event, at: now)
        case .expired(let timer): expire(timer, at: now)
        case .failed(let reason, let wasInvite): fail(reason, wasInvite: wasInvite, at: now)
        case .prepared, .offered, .answered, .restarted: advance(event)
        case .mute, .camera, .flipCamera, .route: adjust(event)
        }
    }

    // MARK: The user

    private mutating func start(
        _ id: UUID, _ peer: CallPeer, _ media: CallMedia, at now: Date
    ) -> [Effect] {
        guard isIdle else { return [] }
        // They are calling already. A second invitation would replace theirs in both cores.
        if let theirs = incoming.first(where: { $0.peer.contactID == peer.contactID }) {
            return accept(theirs.id, withCamera: media == .video, at: now)
        }
        active = ActiveCall(
            id: id, peer: peer, direction: .outgoing, media: media, isCameraOn: media == .video,
            isInCore: false)
        return [.disarm(.farewell), .started, .prepare(media)]
    }

    private mutating func accept(_ id: UUID, withCamera: Bool, at now: Date) -> [Effect] {
        guard let index = incoming.firstIndex(where: { $0.id == id }) else { return [] }
        var effects = isIdle ? [] : end(.hungUp, at: now)
        let call = incoming.remove(at: index)
        var next = ActiveCall(
            id: id, peer: call.peer, direction: .incoming, media: call.media,
            isCameraOn: withCamera, isInCore: true, key: call.key)
        next.encryption = call.key == nil ? .transportOnly : .endToEnd
        active = next
        effects += [
            .disarm(.farewell), .disarm(.ringing(id)), .prepare(withCamera ? .video : .audio),
        ]
        return effects
    }

    private mutating func decline(_ id: UUID) -> [Effect] {
        guard let index = incoming.firstIndex(where: { $0.id == id }) else { return [] }
        let call = incoming.remove(at: index)
        return [
            .disarm(.ringing(id)), .stopRinging(id, .hungUp), .send(call.peer.contactID, .reject),
        ]
    }

    private mutating func confirm(_ goesOn: Bool, at now: Date) -> [Effect] {
        guard active?.phase == .confirming, let offer = active?.heldOffer else { return [] }
        guard goesOn else { return end(.hungUp, at: now) }
        let candidates = active?.heldCandidates ?? []
        active?.heldOffer = nil
        active?.heldCandidates = []
        active?.phase = .connecting
        return [
            .answer(
                Session(
                    description: offer.description, candidates: offer.candidates + candidates),
                nil), .arm(.connection, Self.connectionTime),
        ]
    }

    private mutating func adjust(_ event: Event) -> [Effect] {
        guard let call = active, !call.isOver else { return [] }
        switch event {
        case .mute(let isMuted) where isMuted != call.isMuted:
            active?.isMuted = isMuted
            return [.setMuted(isMuted)]
        case .camera(let isOn) where isOn != call.isCameraOn:
            active?.isCameraOn = isOn
            return [.setCamera(isOn)]
        case .flipCamera where call.isCameraOn:
            active?.usesFrontCamera.toggle()
            return [.flipCamera]
        case .route(let id) where call.routes.contains { $0.id == id }:
            active?.route = id
            return [.select(id)]
        default: return []
        }
    }

    // MARK: The other side

    private mutating func receive(_ event: CallEvent, at now: Date) -> [Effect] {
        switch event {
        case .invitation(let call): return ring(call, at: now)
        case .offer(let contact, let session, let key):
            guard isActive(contact), active?.direction == .outgoing, active?.phase == .calling
            else { return [] }
            guard let offer = Self.read(session), offer.description.type == .offer else {
                return end(.notConnected, at: now)
            }
            active?.key = key
            active?.encryption = key == nil ? .transportOnly : .endToEnd
            guard key != nil else {
                active?.heldOffer = offer
                active?.phase = .confirming
                return [.disarm(.answer), .arm(.connection, Self.connectionTime)]
            }
            active?.phase = .connecting
            return [
                .disarm(.answer), .answer(offer, key), .arm(.connection, Self.connectionTime),
            ]
        case .answer(let contact, let session):
            guard isActive(contact), active?.direction == .incoming, active?.phase == .connecting
            else { return [] }
            guard let answer = Self.read(session), answer.description.type == .answer else {
                return end(.notConnected, at: now)
            }
            return [.finish(answer)]
        case .extra(let contact, let info):
            guard isActive(contact), let call = active else { return [] }
            guard let candidates = CallCodec.unpack(info.rtcIceCandidates, as: [IceCandidate].self)
            else { return [] }
            if call.phase == .confirming {
                active?.heldCandidates += candidates
                return []
            }
            guard let packed = info.rtcSession else {
                return candidates.isEmpty ? [] : [.addCandidates(candidates)]
            }
            guard let description = CallCodec.unpack(packed, as: SessionDescription.self) else {
                return []
            }
            return [.applyRestart(Session(description: description, candidates: candidates))]
        case .ended(let contact):
            var effects: [Effect] = []
            for call in incoming where call.peer.contactID == contact {
                effects += [.disarm(.ringing(call.id)), .stopRinging(call.id, .remoteEnded)]
            }
            incoming.removeAll { $0.peer.contactID == contact }
            if isActive(contact) {
                active?.isInCore = false
                effects += end(.remoteEnded, at: now)
            }
            return effects
        }
    }

    private mutating func ring(_ call: IncomingCall, at now: Date) -> [Effect] {
        guard call.timeLeft(at: now) > 0, known.insert(call.id).inserted else { return [] }
        var effects: [Effect] = []
        for older in incoming where older.peer.contactID == call.peer.contactID {
            effects += [.disarm(.ringing(older.id)), .stopRinging(older.id, .replaced)]
        }
        incoming.removeAll { $0.peer.contactID == call.peer.contactID }
        if isActive(call.peer.contactID) {
            // The core has already put theirs in the place of this one. Ending this one there would
            // end theirs.
            active?.isInCore = false
            effects += end(.replaced, at: now)
        }
        incoming.append(call)
        return effects + [.ring(call), .arm(.ringing(call.id), call.timeLeft(at: now))]
    }

    private func isActive(_ contact: Int64) -> Bool {
        active.map { !$0.isOver && $0.peer.contactID == contact } ?? false
    }

    private static func read(_ session: CallSession) -> Session? {
        guard
            let description = CallCodec.unpack(session.rtcSession, as: SessionDescription.self),
            let candidates = CallCodec.unpack(session.rtcIceCandidates, as: [IceCandidate].self)
        else { return nil }
        return Session(description: description, candidates: candidates)
    }

    // MARK: The engine

    private mutating func advance(_ event: Event) -> [Effect] {
        guard let call = active, !call.isOver else { return [] }
        let contact = call.peer.contactID
        switch event {
        case .prepared where call.phase == .preparing:
            if call.direction == .outgoing {
                active?.phase = .calling
                active?.isInCore = true
                return [
                    .send(contact, .invite(CallType(media: call.media))),
                    .arm(.answer, IncomingCall.ringTime),
                ]
            }
            return [.makeOffer(call.key), .arm(.connection, Self.connectionTime)]
        case .offered(let session) where call.phase == .preparing:
            active?.phase = .connecting
            let packed = CallCodec.session(session.description, session.candidates)
            let offer = CallOffer(callType: CallType(media: call.media), rtcSession: packed)
            return [.send(contact, .offer(offer))]
        case .answered(let session):
            return [
                .send(
                    contact, .answer(CallCodec.session(session.description, session.candidates)))
            ]
        case .restarted(let session):
            return [
                .send(
                    contact,
                    .extra(
                        CallExtraInfo(
                            rtcSession: CallCodec.pack(session.description),
                            rtcIceCandidates: CallCodec.pack(session.candidates))))
            ]
        default: return []
        }
    }

    private mutating func engine(_ event: CallEngineEvent, at now: Date) -> [Effect] {
        guard let call = active, !call.isOver else { return [] }
        switch event {
        case .link(.connected):
            active?.phase = .connected
            guard call.connectedAt == nil else {
                return [.disarm(.reconnection), .disarm(.restart)]
            }
            active?.connectedAt = now
            return [
                .disarm(.connection), .connected, .send(call.peer.contactID, .status(.connected)),
            ]
        case .link(.failed) where call.connectedAt == nil:
            return end(.notConnected, at: now)
        case .link(.failed) where !call.peer.canResume:
            return end(.connectionLost, at: now)
        case .link(.interrupted), .link(.failed):
            guard call.phase == .connected else { return [] }
            active?.phase = .reconnecting
            // Only one side restarts, so that two restarts never meet.
            let restarts = call.peer.canResume && call.direction == .incoming
            return [.arm(.reconnection, Self.reconnectionTime)]
                + (restarts ? [.restart, .arm(.restart, Self.restartInterval)] : [])
        case .candidates(let candidates):
            guard !candidates.isEmpty else { return [] }
            return [
                .send(
                    call.peer.contactID,
                    .extra(CallExtraInfo(rtcIceCandidates: CallCodec.pack(candidates))))
            ]
        case .isRelayed(let isRelayed): active?.isRelayed = isRelayed
        case .peer(let source, true): active?.peerSources.insert(source)
        case .peer(let source, false): active?.peerSources.remove(source)
        case .routes(let routes, let current):
            active?.routes = routes
            active?.route = current
        case .cameraUnavailable: active?.isCameraOn = false
        }
        return []
    }

    // MARK: The end

    private mutating func expire(_ timer: CallTimer, at now: Date) -> [Effect] {
        switch timer {
        case .ringing(let id):
            guard let index = incoming.firstIndex(where: { $0.id == id }) else { return [] }
            incoming.remove(at: index)
            return [.stopRinging(id, .noAnswer)]
        case .answer:
            return active?.phase == .calling ? end(.noAnswer, at: now) : []
        case .connection:
            return active?.connectedAt == nil ? end(.notConnected, at: now) : []
        case .reconnection:
            return active?.phase == .reconnecting ? end(.connectionLost, at: now) : []
        case .restart:
            return active?.phase == .reconnecting
                ? [.restart, .arm(.restart, Self.restartInterval)] : []
        case .farewell:
            if active?.isOver == true { active = nil }
            return []
        }
    }

    private mutating func fail(_ reason: String, wasInvite: Bool, at now: Date) -> [Effect] {
        // The core made no call then, or it has one with this contact that is not ours.
        if wasInvite { active?.isInCore = false }
        return end(.failed(reason), at: now)
    }

    private mutating func end(_ reason: CallEndReason, at now: Date) -> [Effect] {
        guard let call = active, !call.isOver else { return [] }
        active?.phase = .ended(reason)
        active?.endedAt = now
        active?.key = nil
        active?.heldOffer = nil
        active?.heldCandidates = []
        active?.peerSources = []
        active?.isCameraOn = false
        var effects: [Effect] = [.stopEngine(call.id)]
        effects += [.answer, .connection, .reconnection, .restart].map(Effect.disarm)
        if call.isInCore {
            let status: CallStatus? =
                switch reason {
                case .connectionLost: .disconnected
                case .notConnected, .failed: .failed
                case .hungUp, .remoteEnded, .noAnswer, .replaced: nil
                }
            if let status { effects.append(.send(call.peer.contactID, .status(status))) }
            effects.append(.send(call.peer.contactID, .end))
        }
        active?.isInCore = false
        return effects + [.ended(call.id, reason), .arm(.farewell, Self.farewellTime)]
    }
}
