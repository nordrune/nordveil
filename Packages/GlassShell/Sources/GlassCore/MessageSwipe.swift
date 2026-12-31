// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

public enum MessageSwipeAction: Hashable, Sendable {
    case reply
    /// Gives the quick reaction, or takes it back.
    case react
}

extension ReplySwipeDirection {
    public var opposite: ReplySwipeDirection {
        self == .leftToRight ? .rightToLeft : .leftToRight
    }
}

/// Which way each action of a message is pulled. Nil where the message does not allow it. The quick
/// reaction always has the way that replies leave free, so the two never meet.
public struct MessageSwipeWays: Equatable, Sendable {
    public let reply: ReplySwipeDirection?
    public let react: ReplySwipeDirection?

    public init(replyDirection: ReplySwipeDirection, canReply: Bool, canReact: Bool) {
        reply = canReply ? replyDirection : nil
        react = canReact ? replyDirection.opposite : nil
    }

    public var isEmpty: Bool { reply == nil && react == nil }

    func direction(of action: MessageSwipeAction) -> ReplySwipeDirection? {
        switch action {
        case .reply: reply
        case .react: react
        }
    }

    private var all: [(action: MessageSwipeAction, direction: ReplySwipeDirection)] {
        [MessageSwipeAction.reply, .react].compactMap { action in
            direction(of: action).map { (action, $0) }
        }
    }

    /// Decided when the finger comes down. See `ReplySwipe.accepts`.
    public func actions(
        touchAt x: CGFloat, in width: CGFloat, isRightToLeft: Bool
    ) -> Set<MessageSwipeAction> {
        Set(
            all.filter {
                ReplySwipe.accepts(
                    touchAt: x, in: width, direction: $0.direction, isRightToLeft: isRightToLeft)
            }.map(\.action))
    }

    /// Decided once, when the finger starts to move. Nil leaves the touch to the scroll view.
    public func action(
        velocity: CGPoint, among allowed: Set<MessageSwipeAction>
    ) -> MessageSwipeAction? {
        all.first {
            allowed.contains($0.action)
                && ReplySwipe.begins(velocity: velocity, direction: $0.direction)
        }?.action
    }

    /// Whether the system goes back with the same movement as one of these.
    public func sharesBack(_ allowed: Set<MessageSwipeAction>, isRightToLeft: Bool) -> Bool {
        all.contains {
            allowed.contains($0.action)
                && ReplySwipe.sharesBack($0.direction, isRightToLeft: isRightToLeft)
        }
    }
}

/// One finger pulling a message for one action, from the moment that is known until it lets go.
public struct MessageSwipe: Equatable, Sendable {
    public private(set) var action: MessageSwipeAction?
    private var direction = ReplySwipeDirection.leftToRight
    private var pull = ReplySwipe()

    public init() {}

    /// Does nothing for an action that the message does not allow.
    public mutating func begin(_ action: MessageSwipeAction, _ ways: MessageSwipeWays) {
        cancel()
        guard let direction = ways.direction(of: action) else { return }
        (self.action, self.direction) = (action, direction)
    }

    /// `translation` is negative to the left.
    public mutating func move(to translation: CGFloat) {
        guard action != nil else { return }
        pull.move(to: translation, direction: direction)
    }

    /// Lets go. Nil when that was too early.
    public mutating func release() -> MessageSwipeAction? {
        defer { cancel() }
        return isArmed ? action : nil
    }

    /// Keeps the direction, because the mark still fades out on its side.
    public mutating func cancel() {
        action = nil
        pull.cancel()
    }

    var isAtRest: Bool { action == nil && progress == 0 && offset == 0 }

    public var isArmed: Bool { action != nil && pull.isArmed }
    public var progress: CGFloat { pull.progress }
    /// Negative to the left.
    public var offset: CGFloat { pull.offset * direction.sign }
    /// The mark shows where the message was.
    public var isMarkOnTheLeft: Bool { direction == .leftToRight }
}
