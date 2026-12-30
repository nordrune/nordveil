// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

/// The four iPhone Duo postures. Other devices fall into the nearest one by size.
public enum Posture: CaseIterable, Sendable {
    /// Folded portrait, `466x678`, and ordinary iPhones in portrait.
    case compactPortrait
    /// Folded landscape, `678x466`, and ordinary iPhones in landscape.
    case compactLandscape
    /// Unfolded portrait, `669x951`: roomy, but too narrow for two panes.
    case spaciousPortrait
    /// Unfolded landscape, `951x669`, and iPad.
    case split
}

/// Edge that carries iPhone Duo's hardware side rail.
public enum RailEdge: Sendable {
    case leading
    case trailing
}

/// Layout decisions from the measured container, never from size classes or device names.
public struct LayoutMetrics: Equatable, Sendable {
    static let railMinimumInset: CGFloat = 60

    /// Width inside the horizontal safe area.
    public let width: CGFloat
    /// Height including the vertical safe area, so a keyboard never changes the posture.
    public let fullHeight: CGFloat
    public let rail: RailEdge?

    public static let initial = LayoutMetrics(width: 430, fullHeight: 932)

    public init(
        width: CGFloat,
        fullHeight: CGFloat,
        leadingInset: CGFloat = 0,
        trailingInset: CGFloat = 0
    ) {
        self.width = max(0, width.rounded())
        self.fullHeight = max(0, fullHeight.rounded())
        if trailingInset >= Self.railMinimumInset, leadingInset < 1 {
            rail = .trailing
        } else if leadingInset >= Self.railMinimumInset, trailingInset < 1 {
            rail = .leading
        } else {
            rail = nil
        }
    }

    public var posture: Posture {
        if width >= 760, fullHeight >= 560 { return .split }
        if width > fullHeight { return .compactLandscape }
        return width >= 600 ? .spaciousPortrait : .compactPortrait
    }

    public var allowsSplit: Bool { posture == .split }

    public var gutter: CGFloat { width < 420 ? Space.md : Space.lg }

    /// Widest a message bubble or reading column should grow.
    public var readableWidth: CGFloat {
        min(max(0, width - gutter * 2), 560)
    }

    /// Side of a QR code: large enough to scan, and never taller than half the screen.
    public var codeSide: CGFloat {
        min(readableWidth, fullHeight / 2, 280)
    }
}

/// Divider position for a conversation list beside its thread.
public enum SplitRule {
    static let fraction: CGFloat = 0.44
    static let range: ClosedRange<CGFloat> = 270...420

    public static func leadingWidth(in containerWidth: CGFloat) -> CGFloat {
        min(max(containerWidth * fraction, range.lowerBound), range.upperBound).rounded()
    }
}

/// Places items in lines that break where the width ends.
public struct WrappedLines: Equatable, Sendable {
    public let frames: [CGRect]
    public let size: CGSize

    public init(sizes: [CGSize], width: CGFloat, spacing: CGFloat, isTrailing: Bool) {
        var lines: [[CGRect]] = [[]]
        var origin = CGPoint.zero
        var height: CGFloat = 0
        for size in sizes {
            if origin.x > 0, origin.x + size.width > width {
                lines.append([])
                origin = CGPoint(x: 0, y: origin.y + height + spacing)
                height = 0
            }
            lines[lines.count - 1].append(CGRect(origin: origin, size: size))
            origin.x += size.width + spacing
            height = max(height, size.height)
        }
        let widest = lines.compactMap { $0.last?.maxX }.max() ?? 0
        frames = lines.flatMap { line in
            let shift = isTrailing ? widest - (line.last?.maxX ?? 0) : 0
            return line.map { $0.offsetBy(dx: shift, dy: 0) }
        }
        size = CGSize(width: widest, height: origin.y + height)
    }
}
