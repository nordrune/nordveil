// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// How something is doing, told by its shape and not by its colour alone.
public enum StatusMark: CaseIterable, Sendable {
    case good
    case waiting
    case failed
    case idle

    public var symbol: String {
        switch self {
        case .good: "checkmark.circle.fill"
        case .waiting: "ellipsis.circle.fill"
        case .failed: "xmark.circle.fill"
        case .idle: "minus.circle"
        }
    }
}

extension Subscriptions.Health {
    public var mark: StatusMark {
        switch self {
        case .connected: .good
        case .partial: .waiting
        case .offline: .failed
        case .idle: .idle
        }
    }

    /// For the button over the chats, which has no words beside it.
    public var antenna: String {
        switch self {
        case .connected: "antenna.radiowaves.left.and.right"
        case .partial: "arrow.triangle.2.circlepath"
        case .offline: "antenna.radiowaves.left.and.right.slash"
        case .idle: mark.symbol
        }
    }
}

extension ChannelRelay.State {
    public var mark: StatusMark {
        switch self {
        case .active: .good
        case .connecting: .waiting
        case .failed: .failed
        }
    }
}

extension ContactDetails.Route.State {
    public var mark: StatusMark {
        switch self {
        case .connected: .good
        case .connecting: .waiting
        case .failed: .failed
        case .unknown: .idle
        }
    }
}

/// What the system asks of the surfaces under the content.
public struct SurfaceTraits: Equatable, Sendable {
    public let isDark: Bool
    public let hasIncreasedContrast: Bool
    public let reducesTransparency: Bool

    public init(
        isDark: Bool, hasIncreasedContrast: Bool = false, reducesTransparency: Bool = false
    ) {
        self.isDark = isDark
        self.hasIncreasedContrast = hasIncreasedContrast
        self.reducesTransparency = reducesTransparency
    }

    /// Brightness behind everything. True black turns the pixels of an OLED screen off.
    public var canvas: Double { isDark ? 0 : 1 }

    /// Brightness of the bubbles of others, and of cards and fields.
    public var raised: Double {
        if isDark { return hasIncreasedContrast ? 0.2 : 0.15 }
        return hasIncreasedContrast ? 0.88 : 0.92
    }

    /// Accent wash of our own bubbles. White needs less of it than black.
    public var ownBubble: Double { isDark ? GlassTint.bubble : 0.16 }

    /// Strength of small text in bubbles. The secondary colour of the system is too pale for it
    /// in Light Mode.
    public var detail: Double {
        if hasIncreasedContrast { return 1 }
        return isDark ? 0.6 : 0.65
    }

    /// Black behind white symbols over a picture.
    public var scrim: Double {
        if reducesTransparency { return 1 }
        return hasIncreasedContrast ? 0.8 : CameraSize.scrim
    }
}

public enum TextLines {
    /// Room for a name or a preview that has its line for itself at accessibility sizes.
    public static func limit(_ lines: Int, isAccessibilitySize: Bool) -> Int {
        isAccessibilitySize ? lines + 2 : lines
    }
}

public enum TouchTarget {
    /// At least `Space.touch` on both sides, around the same centre.
    public static func rect(around rect: CGRect) -> CGRect {
        rect.insetBy(
            dx: min(0, (rect.width - Space.touch) / 2),
            dy: min(0, (rect.height - Space.touch) / 2))
    }
}
