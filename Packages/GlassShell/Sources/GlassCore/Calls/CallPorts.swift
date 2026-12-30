// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// How one call connects.
public struct CallSetup: Equatable, Sendable {
    public let servers: [IceServer]
    public let relaysOnly: Bool
    /// Nil only after the user agreed to a call without end-to-end encryption.
    public let key: CallKey?

    public init(settings: CallSettings, key: CallKey?) {
        servers = settings.servers
        relaysOnly = settings.hidesAddress
        self.key = key
    }
}

public struct CallRoute: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case receiver
        case speaker
        case headphones
        case bluetooth
        case car
        case other
    }

    public let id: String
    public let kind: Kind
    public let name: String

    public init(id: String, kind: Kind, name: String) {
        self.id = id
        self.kind = kind
        self.name = name
    }

    public var symbol: String {
        switch kind {
        case .receiver: "iphone"
        case .speaker: "speaker.wave.2.fill"
        case .headphones: "headphones"
        case .bluetooth: "beats.headphones"
        case .car: "car.fill"
        case .other: "hifispeaker"
        }
    }
}

public enum CallSource: String, Equatable, Hashable, Sendable {
    case microphone
    case camera
    case screen
}

public enum CallLink: Equatable, Sendable {
    case connected
    /// It may come back on its own.
    case interrupted
    case failed
}

/// What the engine finds out by itself.
public enum CallEngineEvent: Equatable, Sendable {
    case link(CallLink)
    /// Found after the first ones were sent.
    case candidates([IceCandidate])
    case isRelayed(Bool)
    /// The other side sends or stopped sending this.
    case peer(CallSource, Bool)
    case routes([CallRoute], current: CallRoute.ID?)
    /// The camera was turned off because it cannot be used.
    case cameraUnavailable
}

public typealias CallSessionData = (description: SessionDescription, candidates: [IceCandidate])

/// WebRTC, which the app passes in. Every method that belongs to a call that has ended throws
/// `CancellationError`.
@MainActor
public protocol CallEngine: AnyObject {
    /// Asks for the microphone, and for the camera when `media` is video, and opens them. The
    /// controls below already count while it waits for an answer.
    func prepare(
        _ id: UUID, media: CallMedia, usesSystem: Bool,
        report: @escaping @MainActor (CallEngineEvent) -> Void
    ) async throws
    func makeOffer(_ id: UUID, setup: CallSetup) async throws -> CallSessionData
    func answer(
        _ id: UUID, offer: SessionDescription, candidates: [IceCandidate], setup: CallSetup
    ) async throws -> CallSessionData
    func finish(
        _ id: UUID, answer: SessionDescription, candidates: [IceCandidate]
    ) async throws
    func add(_ id: UUID, candidates: [IceCandidate]) async throws
    /// Nil while an earlier restart waits for its answer.
    func restart(_ id: UUID) async throws -> CallSessionData?
    /// The other half of `restart`. Returns our answer, when it was an offer.
    func applyRestart(
        _ id: UUID, _ description: SessionDescription, candidates: [IceCandidate]
    ) async throws -> CallSessionData?

    func setMuted(_ id: UUID, _ isMuted: Bool)
    func setCamera(_ id: UUID, _ isOn: Bool)
    func flipCamera(_ id: UUID, toFront isFront: Bool)
    func select(_ id: UUID, route: CallRoute.ID)
    /// Closes the connection, the microphone, and the camera at once.
    func stop(_ id: UUID)
}

/// What the user did in the system's own call screen.
public enum CallSystemAction: Equatable, Sendable {
    case answer(UUID)
    case end(UUID)
    case mute(UUID, Bool)
    /// The system dropped all calls.
    case reset
}

/// The system's call screen, or our own ringing where it is off.
@MainActor
public protocol CallSystem: AnyObject {
    /// Returns false when there is nothing left to do it with.
    var perform: (@MainActor (CallSystemAction) -> Bool)? { get set }
    /// False where the system screen must not be used at all. Waits until that is known.
    var isAvailable: Bool { get async }

    /// `name` is nil when the system must not learn who it is. Returns false when the system
    /// refuses, for example because of a Focus.
    func ring(_ call: IncomingCall, name: String?) async -> Bool
    /// Returns false when the system refuses. It turns on no sound for that call then.
    func start(_ id: UUID, contact: Int64, name: String?, media: CallMedia) async -> Bool
    /// Asks the system to do it, which comes back through `perform`. False when it will not.
    func request(_ action: CallSystemAction) async -> Bool
    func didConnect(_ id: UUID)
    func didEnd(_ id: UUID, reason: CallEndReason)
}

/// Sounds and vibration of a call that the system does not show.
@MainActor
public protocol CallRinger: AnyObject {
    func startRinging()
    func stopRinging()
}
