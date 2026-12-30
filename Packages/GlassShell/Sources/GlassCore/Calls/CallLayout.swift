// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// Where the small picture of this device's camera rests over a video call.
public enum PreviewCorner: CaseIterable, Sendable {
    case topLeading
    case topTrailing
    case bottomLeading
    case bottomTrailing

    /// The corner a picture belongs to that was let go with its centre at `point`.
    public static func nearest(to point: CGPoint, in size: CGSize) -> PreviewCorner {
        switch (point.x < size.width / 2, point.y < size.height / 2) {
        case (true, true): .topLeading
        case (false, true): .topTrailing
        case (true, false): .bottomLeading
        case (false, false): .bottomTrailing
        }
    }

    /// The centre of a picture that rests here, `margin` away from both edges.
    public func center(of picture: CGSize, in size: CGSize, margin: CGFloat) -> CGPoint {
        let isLeading = self == .topLeading || self == .bottomLeading
        let isTop = self == .topLeading || self == .topTrailing
        let x = margin + picture.width / 2
        let y = margin + picture.height / 2
        return CGPoint(x: isLeading ? x : size.width - x, y: isTop ? y : size.height - y)
    }
}

extension LayoutMetrics {
    /// A quarter of the shorter side, as tall as a camera picture in this orientation.
    public var callPreviewSize: CGSize {
        let short = min(max(min(width, fullHeight) / 4, 90), 160)
        let long = (short * 4 / 3).rounded()
        return width > fullHeight
            ? CGSize(width: long, height: short.rounded())
            : CGSize(width: short.rounded(), height: long)
    }
}
