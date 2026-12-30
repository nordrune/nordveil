// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// How long the app may be away before it asks for Face ID again. Raw values are seconds.
public enum LockDelay: Int, CaseIterable, Sendable {
    case immediately = 0
    case halfMinute = 30
    case minute = 60
    case fiveMinutes = 300
    case quarterHour = 900

    public static let standard = LockDelay.halfMinute

    public var label: String {
        self == .immediately ? "Immediately" : MessageTimer.label(rawValue)
    }

    var duration: Duration { .seconds(rawValue) }
}

/// Decides when content is covered, locked, or dropped from memory. Pure state, no I/O.
public struct PrivacyGate: Equatable, Sendable {
    public enum Phase: Sendable {
        case active
        case inactive
        case background
    }

    public enum Event: Sendable {
        case phase(Phase, at: ContinuousClock.Instant)
        case unlockTapped
        case authenticated(Bool)
        case lockTapped
        case requirementChanged(Bool)
        case lockDelayChanged(LockDelay)
    }

    public enum Effect: Equatable, Sendable {
        case purgePlaintext
        case discardDrafts
        case authenticate
        case load
    }

    public private(set) var lockDelay: LockDelay
    public private(set) var requiresAuthentication: Bool
    public private(set) var isLocked: Bool
    /// Hides content from the app switcher snapshot.
    public private(set) var isCovered = true

    private var isAuthenticating = false
    private var needsLoad = true
    /// Face ID itself makes the scene inactive, so only a cold start or a return from the
    /// background may prompt on its own. Otherwise a failed scan would prompt forever.
    private var mayPrompt = true
    private var backgroundedAt: ContinuousClock.Instant?

    public init(requiresAuthentication: Bool, lockDelay: LockDelay = .standard) {
        self.requiresAuthentication = requiresAuthentication
        self.lockDelay = lockDelay
        isLocked = requiresAuthentication
    }

    public var showsContent: Bool { !isLocked && !isCovered }

    /// Also true in the background, once a return at `now` would lock.
    func isLocked(at now: ContinuousClock.Instant) -> Bool {
        guard !isLocked, requiresAuthentication, let since = backgroundedAt else { return isLocked }
        return since.duration(to: now) >= lockDelay.duration
    }

    public mutating func reduce(_ event: Event) -> [Effect] {
        switch event {
        case .phase(.inactive, _):
            isCovered = true
            return []
        case .phase(.background, let now):
            isCovered = true
            mayPrompt = true
            needsLoad = true
            backgroundedAt = backgroundedAt ?? now
            return [.purgePlaintext]
        case .phase(.active, let now):
            isLocked = isLocked(at: now)
            backgroundedAt = nil
            isCovered = false
            return isLocked ? promptIfAllowed() : loadIfNeeded()
        case .unlockTapped:
            guard isLocked else { return [] }
            mayPrompt = true
            return promptIfAllowed()
        case .authenticated(let success):
            isAuthenticating = false
            guard success, isLocked, backgroundedAt == nil else { return [] }
            isLocked = false
            return loadIfNeeded()
        case .lockTapped:
            guard requiresAuthentication else { return [] }
            isLocked = true
            mayPrompt = false
            needsLoad = true
            return [.purgePlaintext, .discardDrafts]
        case .requirementChanged(let required):
            guard !isLocked else { return [] }
            requiresAuthentication = required
            return []
        case .lockDelayChanged(let delay):
            guard !isLocked else { return [] }
            lockDelay = delay
            return []
        }
    }

    private mutating func promptIfAllowed() -> [Effect] {
        guard mayPrompt, !isAuthenticating else { return [] }
        mayPrompt = false
        isAuthenticating = true
        return [.authenticate]
    }

    private mutating func loadIfNeeded() -> [Effect] {
        guard needsLoad else { return [] }
        needsLoad = false
        return [.load]
    }
}
