// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// What a group member without a photo looks like.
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

/// How the chats look on this device. Holds nothing about them, so it can stay in `UserDefaults`.
public struct AppearanceOptions: Equatable, Sendable {
    private static let avatarsKey = "showsGroupAvatars"
    private static let fallbackKey = "fallbackAvatar"

    /// Beside the messages of others in groups. A direct chat never has them.
    public var showsGroupAvatars: Bool
    public var fallback: FallbackAvatar

    public init(showsGroupAvatars: Bool = false, fallback: FallbackAvatar = .initials) {
        self.showsGroupAvatars = showsGroupAvatars
        self.fallback = fallback
    }

    public init(defaults: UserDefaults) {
        self.init(
            showsGroupAvatars: defaults.bool(forKey: Self.avatarsKey),
            fallback: defaults.string(forKey: Self.fallbackKey).flatMap(FallbackAvatar.init)
                ?? .initials)
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(showsGroupAvatars, forKey: Self.avatarsKey)
        defaults.set(fallback.rawValue, forKey: Self.fallbackKey)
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
