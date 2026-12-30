// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Observation

/// Carries out what `CallMachine` decides. A call outlives a purge and a lock of the chats, because
/// it goes on while the app is in the background, and what it knows is forgotten when it ends.
@MainActor
@Observable
public final class CallCenter {
    public typealias Sleep = @Sendable (TimeInterval) async throws -> Void

    private var machine = CallMachine() {
        didSet {
            if machine.active != active { active = machine.active }
            if machine.incoming != incoming { incoming = machine.incoming }
        }
    }
    public private(set) var active: ActiveCall?
    public private(set) var incoming: [IncomingCall] = []
    /// The call goes on while the user reads the chats.
    public var isMinimized = false
    /// Off means that no call is made and none rings.
    public var isEnabled: Bool {
        didSet { if !isEnabled { abandon() } }
    }
    /// Nil until the core has answered.
    public private(set) var settings: CallSettings?

    @ObservationIgnored weak var shell: ShellModel?
    /// Called when the core is no longer needed for a call, and all of it was sent.
    @ObservationIgnored public var didBecomeIdle: (@MainActor () -> Void)?
    /// Called while the sound of a call that is over still keeps the app running.
    @ObservationIgnored public var willStopSound: (@MainActor () -> Void)?

    private let backend: any CallBackend
    private let engine: any CallEngine
    private let system: any CallSystem
    private let ringer: any CallRinger
    private let sleep: Sleep
    private let now: @MainActor () -> Date
    @ObservationIgnored private var timers: [CallTimer: Task<Void, Never>] = [:]
    /// One step of the engine at a time, and only for the call it was asked for.
    @ObservationIgnored private var engineLane: (call: UUID, last: Task<Void, Never>)?
    /// The core takes commands of a call in their order, also after the call.
    @ObservationIgnored private var wireLane: Task<Void, Never>?
    @ObservationIgnored private var unsentCount = 0
    /// Calls the system's screen shows. The others ring and end only here.
    private var shownBySystem: Set<UUID> = []
    /// Calls the system has not agreed to show yet. It must not hear of them in any other way.
    private var pendingSystem: Set<UUID> = []

    public init(
        isEnabled: Bool = true, backend: any CallBackend, engine: any CallEngine,
        system: any CallSystem, ringer: any CallRinger,
        sleep: @escaping Sleep = { try await Task.sleep(for: .seconds($0)) },
        now: @escaping @MainActor () -> Date = { .now }
    ) {
        self.isEnabled = isEnabled
        self.backend = backend
        self.engine = engine
        self.system = system
        self.ringer = ringer
        self.sleep = sleep
        self.now = now
        system.perform = { [weak self] in self?.systemDid($0) ?? false }
    }

    /// The ones that need a banner in the app.
    public var ringingHere: [IncomingCall] {
        incoming.filter { !shownBySystem.contains($0.id) && !pendingSystem.contains($0.id) }
    }

    public var isInCall: Bool { active.map { !$0.isOver } ?? false }
    /// The core has to stay awake, also in the background.
    public var needsCore: Bool { isInCall || !incoming.isEmpty || unsentCount > 0 }
    /// Sound goes both ways, so iOS lets the app run.
    public var isAudible: Bool { active?.isAudible == true }

    public func canCall(_ chat: Conversation) -> Bool {
        isEnabled && !isInCall && chat.canCall && chat.canSend && chat.callPeer != nil
    }

    // MARK: Settings

    /// Reads the settings, and what has begun to ring while nobody was listening.
    public func refresh() async {
        if let saved = try? await backend.callSettings() { settings = saved }
        guard isEnabled, let calls = try? await backend.incomingCalls() else { return }
        for call in calls { send(.wire(.invitation(call))) }
    }

    /// Throws what the core says. The settings of a running call stay as they are.
    func save(_ next: CallSettings) async throws {
        try await backend.set(next)
        settings = next
    }

    private var wantsSystem: Bool { (settings ?? CallSettings()).usesSystem }

    // MARK: The user

    public func start(_ chat: Conversation, media: CallMedia) {
        guard canCall(chat), let peer = chat.callPeer else { return }
        // They are calling already, and only an answer stops the ringing of the system.
        if let theirs = incoming.first(where: { $0.peer.contactID == peer.contactID }) {
            return accept(theirs.id, withCamera: media == .video)
        }
        isMinimized = false
        send(.start(UUID(), peer, media))
    }

    public func accept(_ id: IncomingCall.ID, withCamera: Bool) {
        isMinimized = false
        cameraChoice = (id, withCamera)
        ask(.answer(id))
    }

    public func decline(_ id: IncomingCall.ID) { ask(.end(id)) }

    public func hangUp() {
        guard let active, !active.isOver else { return }
        ask(.end(active.id))
    }

    public func setMuted(_ isMuted: Bool) {
        guard let active else { return }
        ask(.mute(active.id, isMuted))
    }

    public func setCamera(_ isOn: Bool) {
        guard !isOn || allowsCamera else { return }
        send(.camera(isOn))
    }
    public func flipCamera() { send(.flipCamera) }
    public func select(_ route: CallRoute) { send(.route(route.id)) }
    /// Goes on with a call that their app does not encrypt end to end, or ends it.
    public func confirmUnencrypted(_ goesOn: Bool) { send(.confirm(goesOn)) }

    /// Ends everything without asking the system, because the chats are gone or iOS takes the time.
    public func abandon() {
        for call in incoming { send(.decline(call.id)) }
        send(.hangUp)
    }

    /// iOS takes the time away. Whoever still rings was missed, and not declined.
    public func giveUp() {
        for call in incoming { send(.expired(.ringing(call.id))) }
        send(.hangUp)
    }

    /// What the user chose here before the system confirmed the answer.
    @ObservationIgnored private var cameraChoice: (call: UUID, isOn: Bool)?

    /// A locked app does not show what its camera sends.
    private var allowsCamera: Bool { shell?.gate.isLocked(at: .now) != true }

    private func isRinging(_ id: UUID) -> Bool { incoming.contains { $0.id == id } }

    private func isVideo(_ id: UUID) -> Bool {
        incoming.first { $0.id == id }?.media == .video
    }

    /// The system's screen has to agree, so the action goes there first and comes back as `perform`.
    private func ask(_ action: CallSystemAction) {
        guard let id = action.call, shownBySystem.contains(id) else {
            perform(action)
            return
        }
        Task {
            guard await !system.request(action) else { return }
            if case .answer = action, isRinging(id), shownBySystem.remove(id) != nil {
                // It would never turn the sound on for a call it has not answered.
                system.didEnd(id, reason: .notConnected)
            }
            perform(action)
        }
    }

    /// What the user does on the system's screen can arrive before `ring` returns.
    private func systemDid(_ action: CallSystemAction) -> Bool {
        if let id = action.call, isRinging(id), pendingSystem.remove(id) != nil {
            shownBySystem.insert(id)
        }
        return perform(action)
    }

    @discardableResult
    private func perform(_ action: CallSystemAction) -> Bool {
        switch action {
        case .answer(let id):
            let choice = cameraChoice.flatMap { $0.call == id ? $0.isOn : nil }
            cameraChoice = nil
            isMinimized = false
            send(.accept(id, withCamera: allowsCamera && (choice ?? isVideo(id))))
            return isInCall && active?.id == id
        case .end(let id):
            send(id == active?.id ? .hangUp : .decline(id))
        case .mute(let id, let isMuted):
            if id == active?.id { send(.mute(isMuted)) }
        case .reset: abandon()
        }
        return true
    }

    // MARK: Events

    /// Also for profiles that are not active, because the core answers for each of them.
    func receive(_ event: CallEvent, isSilenced: Bool) {
        if case .invitation = event, !isEnabled || isSilenced { return }
        send(.wire(event))
    }

    private func send(_ event: CallMachine.Event) {
        let effects = machine.reduce(event, at: now())
        effects.forEach(perform)
        reportIdle()
    }

    /// Drops what an older call still says.
    private func send(_ event: CallMachine.Event, for call: UUID) {
        guard active?.id == call else { return }
        send(event)
    }

    private func reportIdle() { if !needsCore { didBecomeIdle?() } }

    private func perform(_ effect: CallMachine.Effect) {
        switch effect {
        case .ring(let call): ring(call)
        case .stopRinging(let id, let reason): stopRinging(id, reason)
        case .connected, .ended: report(effect)
        case .prepare: prepare()
        case .makeOffer(let key):
            step { [self] id in
                .offered(try await outgoing(engine.makeOffer(id, setup: setup(key))))
            }
        case .answer(let offer, let key):
            step { [self] id in
                .answered(
                    try await outgoing(
                        engine.answer(
                            id, offer: offer.description, candidates: offer.candidates,
                            setup: setup(key))))
            }
        case .finish(let answer):
            step { [self] id in
                try await engine.finish(
                    id, answer: answer.description, candidates: answer.candidates)
                return nil
            }
        case .addCandidates(let candidates):
            step(isVital: false) { [self] id in
                try await engine.add(id, candidates: candidates)
                return nil
            }
        case .restart:
            step(isVital: false) { [self] id in
                try await engine.restart(id).map { .restarted(outgoing($0)) }
            }
        case .applyRestart(let session):
            step(isVital: false) { [self] id in
                try await engine.applyRestart(
                    id, session.description, candidates: session.candidates
                ).map { .restarted(outgoing($0)) }
            }
        case .setMuted(let isMuted): if let active { engine.setMuted(active.id, isMuted) }
        case .setCamera(let isOn): if let active { engine.setCamera(active.id, isOn) }
        case .flipCamera(let isFront):
            if let active { engine.flipCamera(active.id, toFront: isFront) }
        case .select(let route): if let active { engine.select(active.id, route: route) }
        case .stopEngine(let id):
            willStopSound?()
            engine.stop(id)
        case .send(let contact, let command): send(command, to: contact)
        case .arm(let timer, let seconds): arm(timer, seconds)
        case .disarm(let timer): timers.removeValue(forKey: timer)?.cancel()
        }
    }

    // MARK: Ringing

    /// Someone who looks at the unlocked app sees the name anyway. Everywhere else it follows the
    /// choice for notifications.
    private func systemName(_ peer: CallPeer) -> String? {
        shell.map { $0.gate.showsContent || $0.alerts.preview != .hidden } == true
            ? peer.name : nil
    }

    private func ring(_ call: IncomingCall) {
        guard wantsSystem else { return ringer.startRinging() }
        pendingSystem.insert(call.id)
        let name = systemName(call.peer)
        Task {
            let isAvailable = await system.isAvailable
            guard isAvailable, isRinging(call.id) else {
                pendingSystem.remove(call.id)
                if isRinging(call.id) { ringer.startRinging() }
                return
            }
            let isShown = await system.ring(call, name: name)
            // A Focus or a full screen refused it. The banner in the app stays without a sound.
            guard pendingSystem.remove(call.id) != nil, isShown else { return }
            // It ended, or was answered in the app, which goes on without the system.
            guard isRinging(call.id) else { return system.didEnd(call.id, reason: .remoteEnded) }
            shownBySystem.insert(call.id)
        }
    }

    private func stopRinging(_ id: UUID, _ reason: CallEndReason) {
        if shownBySystem.remove(id) != nil { system.didEnd(id, reason: reason) }
        if incoming.isEmpty { ringer.stopRinging() }
    }

    private func report(_ effect: CallMachine.Effect) {
        switch effect {
        case .connected:
            if let active, shownBySystem.contains(active.id) { system.didConnect(active.id) }
        case .ended(let id, let reason):
            if shownBySystem.remove(id) != nil { system.didEnd(id, reason: reason) }
        default: break
        }
    }

    // MARK: The engine

    private func setup(_ key: CallKey?) -> CallSetup {
        CallSetup(settings: settings ?? CallSettings(), key: key)
    }

    /// WebRTC already keeps to the relays. This makes sure that nothing else ever names an address.
    private func outgoing(_ candidates: [IceCandidate]) -> [IceCandidate] {
        (settings ?? CallSettings()).hidesAddress ? candidates.filter(\.isRelayed) : candidates
    }

    private func outgoing(_ data: CallSessionData) -> CallMachine.Session {
        CallMachine.Session(
            description: data.description, candidates: outgoing(data.candidates))
    }

    /// Throws for a call that has ended while its step was waiting.
    private func running(_ id: UUID) throws -> ActiveCall {
        guard let active, active.id == id, !active.isOver else { throw CancellationError() }
        return active
    }

    /// Shows an outgoing call on the system's screen. One that it refuses goes on without it.
    private func show(_ id: UUID) async throws {
        guard wantsSystem, await system.isAvailable else { return }
        let call = try running(id)
        guard
            await system.start(
                id, contact: call.peer.contactID, name: systemName(call.peer), media: call.media)
        else { return }
        guard (try? running(id)) != nil else { return system.didEnd(id, reason: .hungUp) }
        shownBySystem.insert(id)
    }

    private func prepare() {
        ringer.stopRinging()
        shell?.makeRoomForCall()
        step { [self] id in
            // An empty answer about the servers must never show the address of this device.
            if settings == nil { settings = try await backend.callSettings() }
            if let problem = settings?.problem { throw CallProblem(errorDescription: problem) }
            if try running(id).direction == .outgoing { try await show(id) }
            let media: CallMedia = try running(id).isCameraOn ? .video : .audio
            try await engine.prepare(
                id, media: media, usesSystem: shownBySystem.contains(id)
            ) { [weak self] event in
                guard let self else { return }
                if case .candidates(let found) = event {
                    send(.engine(.candidates(outgoing(found))), for: id)
                } else {
                    send(.engine(event), for: id)
                }
            }
            applyControls(to: try running(id), opened: media)
            return .prepared
        }
    }

    /// What the user chose before the engine knew the call.
    private func applyControls(to call: ActiveCall, opened media: CallMedia) {
        if call.isMuted { engine.setMuted(call.id, true) }
        if !call.usesFrontCamera { engine.flipCamera(call.id, toFront: false) }
        if call.isCameraOn != (media == .video) { engine.setCamera(call.id, call.isCameraOn) }
    }

    /// The first failure of a vital step ends the call. The others are only a chance missed.
    private func step(
        isVital: Bool = true,
        _ work: @escaping @MainActor (UUID) async throws -> CallMachine.Event?
    ) {
        guard let id = active?.id else { return }
        let previous = engineLane?.call == id ? engineLane?.last : nil
        let next = Task {
            await previous?.value
            guard active?.id == id, isInCall else { return }
            do {
                if let event = try await work(id) { send(event, for: id) }
            } catch is CancellationError {
            } catch {
                guard isVital else { return }
                send(.failed(ShellModel.describe(error), wasInvite: false), for: id)
            }
        }
        engineLane = (id, next)
    }

    // MARK: The core

    private func send(_ command: CallCommand, to contact: Int64) {
        let previous = wireLane
        let id = active?.id
        unsentCount += 1
        wireLane = Task {
            await previous?.value
            do {
                try await backend.send(command, to: contact)
            } catch {
                if let id, command.isVital {
                    send(
                        .failed(ShellModel.describe(error), wasInvite: command.isInvite), for: id)
                }
            }
            unsentCount -= 1
            reportIdle()
        }
    }

    private func arm(_ timer: CallTimer, _ seconds: TimeInterval) {
        timers.removeValue(forKey: timer)?.cancel()
        timers[timer] = Task { [sleep] in
            do { try await sleep(seconds) } catch { return }
            guard !Task.isCancelled else { return }
            timers[timer] = nil
            send(.expired(timer))
        }
    }
}

struct CallProblem: LocalizedError {
    let errorDescription: String?
}

extension CallSystemAction {
    var call: UUID? {
        switch self {
        case .answer(let id), .end(let id), .mute(let id, _): id
        case .reset: nil
        }
    }
}

extension CallCommand {
    fileprivate var isInvite: Bool { if case .invite = self { true } else { false } }

    /// Without these the other side waits for nothing.
    fileprivate var isVital: Bool {
        switch self {
        case .invite, .offer, .answer: true
        case .reject, .extra, .end, .status: false
        }
    }
}
