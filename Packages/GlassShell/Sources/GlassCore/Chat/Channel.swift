// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// A server that passes the posts of one channel on.
public struct ChannelRelay: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case connecting
        case active
        case failed
    }

    public let id: Int64
    public let name: String
    public let state: State

    public init(id: Int64, name: String, state: State) {
        self.id = id
        self.name = name
        self.state = state
    }
}

/// A channel right after it was made. The core answers before any relay is active, and until then
/// nobody can join.
public struct NewChannel: Equatable, Sendable {
    public let conversation: Conversation
    public let link: GroupLink
    public internal(set) var relays: [ChannelRelay]

    public init(conversation: Conversation, link: GroupLink, relays: [ChannelRelay]) {
        self.conversation = conversation
        self.link = link
        self.relays = relays
    }
}

extension ServerList {
    /// Upstream's app also uses three.
    static let relaysForChannel = 3

    /// Random relays for a new channel, spread over as many operators as possible, so no single one
    /// carries it alone. The user's own come first.
    func pickRelays(using random: inout some RandomNumberGenerator) -> [Int64] {
        var own: [[Int64]] = []
        var operators: [[Int64]] = []
        for group in groups where group.operator?.isEnabled ?? true {
            let relays = group.relays.filter(\.isEnabled).compactMap(\.savedID)
                .shuffled(using: &random)
            if group.operator == nil {
                own += relays.map { [$0] }
            } else if !relays.isEmpty {
                operators.append(relays)
            }
        }
        let queues = own.prefix(1) + (own.dropFirst() + operators).shuffled(using: &random)
        let depth = queues.map(\.count).max() ?? 0
        let order = (0..<depth).flatMap { round in
            queues.compactMap { round < $0.count ? $0[round] : nil }
        }
        return Array(order.prefix(Self.relaysForChannel))
    }
}
