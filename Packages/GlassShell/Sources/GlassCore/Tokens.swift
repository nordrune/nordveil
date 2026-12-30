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
}

/// Longest sides of a photo.
public enum PhotoSize {
    public static let bubbleWidth: CGFloat = 260
    public static let bubbleHeight: CGFloat = 320
    /// In the composer.
    public static let staged: CGFloat = 56
}

public enum Radius {
    public static let field: CGFloat = 10
    public static let card: CGFloat = 16
    public static let panel: CGFloat = 24
}

public enum GlassTint {
    /// Strongest accent wash allowed on glass. Anything heavier turns it milky.
    public static let selected: Double = 0.12
    /// Fill of our own message bubbles, which are content and not glass.
    public static let bubble: Double = 0.24
}
