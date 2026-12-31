// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

public enum Space {
    public static let xxs: CGFloat = 2
    public static let xs: CGFloat = 4
    public static let sm: CGFloat = 8
    public static let md: CGFloat = 12
    public static let lg: CGFloat = 16
    public static let xl: CGFloat = 24
    /// Side of an avatar and of a round composer control.
    public static let control: CGFloat = 40
    /// Smallest side of something to tap in a bar of its own.
    public static let touch: CGFloat = 44
}

/// Sides of the round pictures of people and groups. Lists use `Space.control`.
public enum AvatarSize {
    public static let title: CGFloat = 28
    /// In the list that shows nothing else, where it is also what the user taps.
    public static let rail: CGFloat = 44
    public static let info: CGFloat = 88

    /// Avatars beside text grow with it up to half again. The others have a fixed place.
    public static func scaled(_ size: CGFloat, by scale: CGFloat) -> CGFloat {
        size == Space.control ? (size * min(max(scale, 1), 1.5)).rounded() : size
    }
}

/// Longest sides of a photo.
public enum PhotoSize {
    public static let bubbleWidth: CGFloat = 260
    public static let bubbleHeight: CGFloat = 320
    /// Side of the squares in the composer.
    public static let staged: CGFloat = 96
    /// The same where the screen is low.
    public static let stagedLow: CGFloat = 64
    /// Their height where the keyboard and large text leave even less.
    public static let stagedTight: CGFloat = Space.touch
}

public enum Radius {
    public static let field: CGFloat = 10
    public static let card: CGFloat = 16
    public static let panel: CGFloat = 24
}

public enum Stroke {
    /// Around the avatar of the open chat, and the gap inside it.
    public static let ring: CGFloat = 2
    /// Around bubbles, cards, and choices when the system asks for more contrast, and always around
    /// the media panel.
    public static let border: CGFloat = 1
}

public enum GlassTint {
    /// Strongest accent wash allowed on glass. Anything heavier turns it milky.
    public static let selected: Double = 0.12
    /// Accent wash of content that is ours or chosen, such as our bubbles in Dark Mode.
    public static let bubble: Double = 0.24
    /// Behind code, hidden text, and the user's own name in a message.
    public static let text: Double = 0.08
}

public enum CallSize {
    /// Round buttons of the call screen.
    public static let control: CGFloat = 56
    public static let avatar: CGFloat = 128
}

public enum CameraSize {
    public static let shutter: CGFloat = 72
    /// The mark where the user tapped to focus.
    public static let focus: CGFloat = 76
    /// Black behind controls over a live picture, so white symbols stay readable on snow.
    public static let scrim: Double = 0.6
}
