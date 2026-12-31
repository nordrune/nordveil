// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// What of the composer fits between the navigation bar and the keyboard.
public struct ComposerLayout: Equatable, Sendable {
    /// Height of a line at the standard text size.
    public static let line: CGFloat = 21
    /// Over and under the content of the field.
    public static let padding = Space.md

    /// Side of the squares in the strip.
    public let chipSide: CGFloat
    /// More text scrolls.
    public let maxLines: Int

    /// `room` is for the whole field, and `above` is what a quote or a voice message takes of it.
    public init(
        room: CGFloat, above: CGFloat, line: CGFloat, hasChips: Bool, posture: Posture,
        isLargeText: Bool
    ) {
        let isLow = posture == .compactLandscape
        let sides =
            (isLow ? [] : [PhotoSize.staged]) + [PhotoSize.stagedLow, PhotoSize.stagedTight]
        let wanted = isLow || isLargeText ? 3 : 6
        // Not measured yet.
        guard room > 0, line > 0 else {
            (chipSide, maxLines) = (sides[0], wanted)
            return
        }
        let left = room - Self.padding * 2 - (above > 0 ? above + Space.sm : 0)
        let side = sides.first { $0 + Space.sm + line <= left } ?? PhotoSize.stagedTight
        let forText = left - (hasChips ? side + Space.sm : 0)
        chipSide = side
        maxLines = min(wanted, max(1, Int(forText / line)))
    }
}
