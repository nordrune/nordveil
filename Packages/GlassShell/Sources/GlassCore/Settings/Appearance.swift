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

/// Light, dark, or whatever the device uses now.
public enum AppearanceMode: String, CaseIterable, Sendable {
    case system
    case light
    case dark

    public var label: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    /// A call is a dark stage, and the clock above it has to stay readable.
    public func shown(underCall isUnderCall: Bool) -> AppearanceMode {
        isUnderCall ? .dark : self
    }
}

/// The icon on the Home Screen. iOS remembers the choice, so the app never saves it.
public enum AppIconOption: String, CaseIterable, Sendable {
    case oledFog
    case fjordMist
    case auroraHorizon
    case warmDusk

    /// An icon this version does not know counts as the default.
    public init(alternateIconName: String?) {
        self = Self.allCases.first { $0.alternateIconName == alternateIconName } ?? .oledFog
    }

    public var label: String {
        switch self {
        case .oledFog: "OLED Fog"
        case .fjordMist: "Fjord Mist"
        case .auroraHorizon: "Aurora Horizon"
        case .warmDusk: "Warm Dusk"
        }
    }

    /// What iOS calls it. Nil is the default icon.
    public var alternateIconName: String? {
        switch self {
        case .oledFog: nil
        case .fjordMist: "AppIconFjordMist"
        case .auroraHorizon: "AppIconAuroraHorizon"
        case .warmDusk: "AppIconWarmDusk"
        }
    }

    public var previewAssetName: String {
        switch self {
        case .oledFog: "IconPreviewOledFog"
        case .fjordMist: "IconPreviewFjordMist"
        case .auroraHorizon: "IconPreviewAuroraHorizon"
        case .warmDusk: "IconPreviewWarmDusk"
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
    private static let modeKey = "appearanceMode"
    private static let avatarsKey = "showsGroupAvatars"
    private static let fallbackKey = "fallbackAvatar"
    private static let replySwipeKey = "replySwipeDirection"

    public var mode: AppearanceMode
    /// Beside the messages of others in groups. A direct chat never has them.
    public var showsGroupAvatars: Bool
    public var fallback: FallbackAvatar
    public var replySwipeDirection: ReplySwipeDirection

    public init(
        mode: AppearanceMode = .system, showsGroupAvatars: Bool = false,
        fallback: FallbackAvatar = .initials,
        replySwipeDirection: ReplySwipeDirection = .leftToRight
    ) {
        self.mode = mode
        self.showsGroupAvatars = showsGroupAvatars
        self.fallback = fallback
        self.replySwipeDirection = replySwipeDirection
    }

    public init(defaults: UserDefaults) {
        self.init(
            mode: defaults.string(forKey: Self.modeKey).flatMap(AppearanceMode.init) ?? .system,
            showsGroupAvatars: defaults.bool(forKey: Self.avatarsKey),
            fallback: defaults.string(forKey: Self.fallbackKey).flatMap(FallbackAvatar.init)
                ?? .initials,
            replySwipeDirection: defaults.string(forKey: Self.replySwipeKey)
                .flatMap(ReplySwipeDirection.init) ?? .leftToRight)
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(mode.rawValue, forKey: Self.modeKey)
        defaults.set(showsGroupAvatars, forKey: Self.avatarsKey)
        defaults.set(fallback.rawValue, forKey: Self.fallbackKey)
        defaults.set(replySwipeDirection.rawValue, forKey: Self.replySwipeKey)
    }
}

extension ShellModel {
    /// Of the window. Screens that are dark by nature set their own.
    public var shownAppearance: AppearanceMode {
        appearance.mode.shown(underCall: calls?.active != nil && calls?.isMinimized == false)
    }

    /// False where the app or the device has only one icon.
    public var canChangeAppIcon: Bool { setAppIcon != nil && supportsAppIcons }

    /// Shows the choice only after iOS has taken it, so a failure keeps the icon before it.
    public func selectAppIcon(_ option: AppIconOption) async {
        guard canChangeAppIcon, let setAppIcon, !isChangingAppIcon, option != appIcon else {
            return
        }
        isChangingAppIcon = true
        defer { isChangingAppIcon = false }
        await perform("Could not change the app icon") {
            try await setAppIcon(option)
            appIcon = option
        }
    }

    /// Takes over what iOS shows now, and changes nothing there.
    public func syncAppIcon(_ option: AppIconOption, isSupported: Bool = true) {
        supportsAppIcons = isSupported
        appIcon = option
    }

    /// Posts in the name of a channel have no sender, and so no avatar.
    public func showsAvatar(of message: Message) -> Bool {
        guard appearance.showsGroupAvatars, !message.isOutgoing, message.sender != nil,
            case .group? = selected?.ref
        else { return false }
        return true
    }
}
