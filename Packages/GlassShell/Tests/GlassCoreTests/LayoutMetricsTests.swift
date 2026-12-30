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

private let duo: CGFloat = 867

@Suite struct SplitStateTests {
    @Test func untouchedSplitLeavesTheThreadTheWiderPane() {
        for width in [CGFloat(760), duo, 951, 1366] {
            let list = SplitState().width(in: width)
            #expect((270...420).contains(list))
            #expect(width - list > list)
        }
    }

    @Test(arguments: [
        (CGFloat(-20), CGFloat(280)), (-130, 220), (-159, 220), (60, 360), (500, 440),
    ])
    func dragStaysInRange(distance: CGFloat, width: CGFloat) {
        let next = SplitState(preferredWidth: 300).dragged(by: distance, in: duo)
        #expect(!next.isCollapsed && next.width(in: duo) == width)
    }

    @Test func threadStaysUsableInANarrowContainer() {
        let wide = SplitState(preferredWidth: 440)
        #expect(wide.width(in: 760) == 760 - SplitState.threadMinimum)
        #expect(wide.dragged(by: 200, in: 760).width(in: 760) == 360)
        #expect(wide.width(in: duo) == 440, "Only this container was too narrow")
        #expect(wide.width(in: 300) == 220)
    }

    @Test func dragPastTheThresholdHidesTheListAndRemembersItsWidth() {
        let start = SplitState(preferredWidth: 380)
        let hidden = start.dragged(by: -241, in: duo)
        #expect(hidden.isCollapsed && hidden.width(in: duo) == 0)
        #expect(hidden.listWidth(in: duo) == 380)
        #expect(hidden.toggled() == start)
        #expect(!start.dragged(by: -240, in: duo).isCollapsed)
        #expect(start.dragged(by: -100, in: duo).width(in: duo) == 280, "The finger came back")
    }

    @Test func swipeFromTheEdgeBringsItBackAsItWas() {
        let hidden = SplitState(preferredWidth: 380, isCollapsed: true)
        #expect(hidden.dragged(by: 43, in: duo) == hidden)
        #expect(hidden.dragged(by: -80, in: duo) == hidden)
        #expect(hidden.dragged(by: 44, in: duo).width(in: duo) == 380)
        #expect(hidden.dragged(by: 300, in: duo).width(in: duo) == 380)
    }

    @Test func toggleKeepsAnUntouchedWidthUntouched() {
        let hidden = SplitState().toggled()
        #expect(hidden.isCollapsed && hidden.preferredWidth == nil)
        #expect(hidden.toggled() == SplitState())
    }

    @Test func stepsStayInRangeAndOnlyAWiderOneShowsTheList() {
        let narrow = SplitState(preferredWidth: 220)
        #expect(narrow.stepped(wider: false, in: duo) == narrow)
        #expect(narrow.stepped(wider: true, in: duo).width(in: duo) == 260)
        let hidden = narrow.toggled()
        #expect(hidden.stepped(wider: false, in: duo) == hidden)
        #expect(hidden.stepped(wider: true, in: duo) == narrow)
    }

    @Test(arguments: [(CGFloat(9), CGFloat(220)), (9_000, 440), (.nan, 381), (.infinity, 381)])
    func savedWidthIsChecked(saved: CGFloat, width: CGFloat) {
        #expect(SplitState(preferredWidth: saved).width(in: duo) == width)
    }
}

@Test func pillsWrapInsideTheWidth() {
    let pills = [60, 50, 40, 30].map { CGSize(width: $0, height: 20) }
    let lines = WrappedLines(sizes: pills, width: 120, spacing: 4, isTrailing: false)
    #expect(lines.frames.map(\.minX) == [0, 64, 0, 44])
    #expect(lines.frames.map(\.minY) == [0, 0, 24, 24])
    #expect(lines.size == CGSize(width: 114, height: 44))
    let trailing = WrappedLines(sizes: pills, width: 120, spacing: 4, isTrailing: true)
    #expect(trailing.frames.map(\.maxX) == [60, 114, 80, 114])
    let one = WrappedLines(sizes: pills, width: .infinity, spacing: 4, isTrailing: true)
    #expect(one.size == CGSize(width: 192, height: 20))
    #expect(WrappedLines(sizes: [], width: 9, spacing: 4, isTrailing: false).size == .zero)
}
