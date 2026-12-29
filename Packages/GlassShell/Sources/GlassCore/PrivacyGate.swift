// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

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
    }

    public enum Effect: Equatable, Sendable {
        case purgePlaintext
        case discardDrafts
        case authenticate
        case load
    }

    public let gracePeriod: Duration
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

    public init(requiresAuthentication: Bool, gracePeriod: Duration = .seconds(30)) {
        self.requiresAuthentication = requiresAuthentication
        self.gracePeriod = gracePeriod
        isLocked = requiresAuthentication
    }

    public var showsContent: Bool { !isLocked && !isCovered }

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
            if requiresAuthentication, let since = backgroundedAt,
                since.duration(to: now) >= gracePeriod
            {
                isLocked = true
            }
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
