// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

@Test(arguments: [
    (LayoutMetrics(width: 382, fullHeight: 678, trailingInset: 84), Posture.compactPortrait),
    (LayoutMetrics(width: 594, fullHeight: 466, trailingInset: 84), .compactLandscape),
    (LayoutMetrics(width: 594, fullHeight: 466, leadingInset: 84), .compactLandscape),
    (LayoutMetrics(width: 669, fullHeight: 951), .spaciousPortrait),
    (LayoutMetrics(width: 867, fullHeight: 669, trailingInset: 84), .split),
    (LayoutMetrics(width: 440, fullHeight: 956), .compactPortrait),
    (
        LayoutMetrics(width: 832, fullHeight: 440, leadingInset: 62, trailingInset: 62),
        .compactLandscape
    ),
])
func postureComesFromMeasuredSize(metrics: LayoutMetrics, posture: Posture) {
    #expect(metrics.posture == posture)
    #expect(metrics.allowsSplit == (posture == .split))
}

@Test func railNeedsAOneSidedInset() {
    #expect(LayoutMetrics(width: 382, fullHeight: 678, trailingInset: 84).rail == .trailing)
    #expect(LayoutMetrics(width: 594, fullHeight: 466, leadingInset: 84).rail == .leading)
    #expect(
        LayoutMetrics(width: 832, fullHeight: 440, leadingInset: 62, trailingInset: 62).rail == nil)
    #expect(LayoutMetrics(width: 669, fullHeight: 951).rail == nil)
}

@Test func splitLeavesTheThreadTheWiderPane() {
    for width in [CGFloat(760), 867, 951, 1366] {
        let leading = SplitRule.leadingWidth(in: width)
        #expect(SplitRule.range.contains(leading))
        #expect(width - leading > leading)
    }
}
