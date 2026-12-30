// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// The queues this device listens on, and how many of them a server has confirmed.
public struct Subscriptions: Equatable, Sendable {
    public enum Health: Equatable, Sendable {
        /// Nothing to listen to yet, and no server connected.
        case idle
        case offline
        case partial
        case connected
    }

    public let active: Int
    public let pending: Int
    /// At least one server is connected.
    public let hasSession: Bool

    public init(active: Int, pending: Int, hasSession: Bool) {
        self.active = active
        self.pending = pending
        self.hasSession = hasSession
    }

    public var total: Int { active + pending }
    /// Zero to one.
    public var share: Double { total == 0 ? 0 : Double(active) / Double(total) }

    public var health: Health {
        if total == 0 { return hasSession ? .connected : .idle }
        guard hasSession || active > 0 else { return .offline }
        return pending == 0 ? .connected : .partial
    }
}

/// `PresentedServersSummary`: what the servers did since the counters started.
public struct ServerStats: Equatable, Sendable {
    public struct Server: Identifiable, Equatable, Sendable {
        public let address: String
        public let isConnected: Bool
        /// Nil where this device listens for nothing.
        public let subscriptions: Subscriptions?

        public var id: String { address }
        public var name: String { ServerAddress(address)?.name ?? address }
        public var health: Subscriptions.Health {
            subscriptions?.health ?? (isConnected ? .connected : .idle)
        }
    }

    public struct Messages: Equatable, Sendable {
        public let sent: Int
        /// The part of `sent` that went through private routing.
        public let sentPrivately: Int
        public let received: Int
        public let subscriptions: Subscriptions
        public let connected: [Server]
        public let earlier: [Server]
        /// Only other servers talk to these, so they never see this device.
        public let proxied: [Server]
    }

    public struct Files: Equatable, Sendable {
        public let uploaded: Int64
        public let downloaded: Int64
        public let connected: [Server]
        public let earlier: [Server]
    }

    /// The counters of one profile, or of all of them.
    public struct Scope: Equatable, Sendable {
        public let messages: Messages
        public let files: Files
    }

    public let since: Date
    public let profile: Scope
    public let everyone: Scope
}
