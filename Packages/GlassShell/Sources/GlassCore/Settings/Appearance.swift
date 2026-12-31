// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// What a contact, group, channel, or member without a photo looks like.
public enum FallbackAvatar: String, CaseIterable, Sendable {
    case initials
    case geometricFace
    case pixelFace
    case pixelIdenticon

    public var label: String {
        switch self {
        case .initials: "Initials"
        case .geometricFace: "Geometric Face"
        case .pixelFace: "Pixel Face"
        case .pixelIdenticon: "Pixel Identicon"
        }
    }
}

/// Which way a message is pulled to answer it.
public enum ReplySwipeDirection: String, CaseIterable, Sendable {
    case leftToRight
    case rightToLeft

    public var label: String {
        switch self {
        case .leftToRight: "Left to right"
        case .rightToLeft: "Right to left"
        }
    }

    /// Of a movement this way along the x axis.
    public var sign: CGFloat { self == .leftToRight ? 1 : -1 }
}

/// How the chats look on this device. Holds nothing about them, so it can stay in `UserDefaults`.
public struct AppearanceOptions: Equatable, Sendable {
    private static let avatarsKey = "showsGroupAvatars"
    private static let fallbackKey = "fallbackAvatar"
    private static let replySwipeKey = "replySwipeDirection"

    /// Beside the messages of others in groups. A direct chat never has them.
    public var showsGroupAvatars: Bool
    public var fallback: FallbackAvatar
    public var replySwipeDirection: ReplySwipeDirection

    public init(
        showsGroupAvatars: Bool = false, fallback: FallbackAvatar = .initials,
        replySwipeDirection: ReplySwipeDirection = .leftToRight
    ) {
        self.showsGroupAvatars = showsGroupAvatars
        self.fallback = fallback
        self.replySwipeDirection = replySwipeDirection
    }

    public init(defaults: UserDefaults) {
        self.init(
            showsGroupAvatars: defaults.bool(forKey: Self.avatarsKey),
            fallback: defaults.string(forKey: Self.fallbackKey).flatMap(FallbackAvatar.init)
                ?? .initials,
            replySwipeDirection: defaults.string(forKey: Self.replySwipeKey)
                .flatMap(ReplySwipeDirection.init) ?? .leftToRight)
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(showsGroupAvatars, forKey: Self.avatarsKey)
        defaults.set(fallback.rawValue, forKey: Self.fallbackKey)
        defaults.set(replySwipeDirection.rawValue, forKey: Self.replySwipeKey)
    }
}

extension ShellModel {
    /// Posts in the name of a channel have no sender, and so no avatar.
    public func showsAvatar(of message: Message) -> Bool {
        guard appearance.showsGroupAvatars, !message.isOutgoing, message.sender != nil,
            case .group? = selected?.ref
        else { return false }
        return true
    }
}
