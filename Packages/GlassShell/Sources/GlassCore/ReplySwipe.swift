// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// One finger pulling a message sideways to answer it. From left to right the system goes back to the
/// chat list, so there the edge of the window stays with it.
public struct ReplySwipe: Equatable, Sendable {
    /// Points to pull before letting go answers the message.
    static let distance: CGFloat = 56
    /// The message never gets further than this past `distance`.
    static let give: CGFloat = 24
    /// How much faster than up or down the finger has to go sideways. Everything else scrolls.
    static let dominance: CGFloat = 1.5
    /// How far from the left edge of the window a touch still goes back.
    static let backEdge: CGFloat = 32

    private var pull: CGFloat = 0

    public init() {}

    /// Decided when the finger comes down. `x` is from the left edge of the window.
    public static func accepts(touchAt x: CGFloat, direction: ReplySwipeDirection) -> Bool {
        direction == .rightToLeft || x > backEdge
    }

    /// Decided once, when the finger starts to move.
    public static func begins(velocity: CGPoint, direction: ReplySwipeDirection) -> Bool {
        velocity.x * direction.sign > abs(velocity.y) * dominance
    }

    /// `translation` is negative to the left.
    public mutating func move(to translation: CGFloat, direction: ReplySwipeDirection) {
        pull = max(0, translation * direction.sign)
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

    /// How far the message is from its place, either way. It resists once letting go is enough.
    public var offset: CGFloat {
        let extra = max(0, pull - Self.distance)
        return min(pull, Self.distance) + extra * Self.give / (extra + Self.give)
    }

    /// From 0 at rest to 1 when letting go is enough.
    public var progress: CGFloat { min(1, pull / Self.distance) }
}
