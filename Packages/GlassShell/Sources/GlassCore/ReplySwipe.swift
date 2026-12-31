// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// One finger pulling a message to the left to answer it. The other way belongs to the system, which
/// goes back to the chat list from anywhere in a thread and not only from its edge.
public struct ReplySwipe: Equatable, Sendable {
    /// Points to pull before letting go answers the message.
    static let distance: CGFloat = 56
    /// The message never gets further than this past `distance`.
    static let give: CGFloat = 24
    /// How much faster than up or down the finger has to go left. Everything else scrolls.
    static let dominance: CGFloat = 1.5

    private var pull: CGFloat = 0

    public init() {}

    /// Decided once, when the finger starts to move.
    public static func begins(velocity: CGPoint) -> Bool {
        -velocity.x > abs(velocity.y) * dominance
    }

    /// `translation` is negative to the left.
    public mutating func move(to translation: CGFloat) {
        pull = max(0, -translation)
    }

    /// Lets go, and says whether that answers the message.
    public mutating func release() -> Bool {
        defer { cancel() }
        return isArmed
    }

    public mutating func cancel() {
        pull = 0
    }

    public var isArmed: Bool { pull >= Self.distance }

    /// How far the message is to the left. It resists once letting go is enough.
    public var offset: CGFloat {
        let extra = max(0, pull - Self.distance)
        return min(pull, Self.distance) + extra * Self.give / (extra + Self.give)
    }

    /// From 0 at rest to 1 when letting go is enough.
    public var progress: CGFloat { min(1, pull / Self.distance) }
}
