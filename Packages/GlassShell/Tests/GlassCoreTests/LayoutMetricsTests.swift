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
        (CGFloat(-20), CGFloat(280)), (-100, 220), (-130, 220), (60, 360), (500, 440),
    ])
    func dragStaysInRange(distance: CGFloat, width: CGFloat) {
        let next = SplitState(preferredWidth: 300).dragged(by: distance, in: duo)
        #expect(next.mode == .expanded && next.width(in: duo) == width)
    }

    @Test func threadStaysUsableInANarrowContainer() {
        let wide = SplitState(preferredWidth: 440)
        #expect(wide.width(in: 760) == 760 - SplitState.threadMinimum)
        #expect(wide.dragged(by: 200, in: 760).width(in: 760) == 360)
        #expect(wide.width(in: duo) == 440, "Only this container was too narrow")
        #expect(wide.width(in: 300) == 220)
    }

    @Test func dragInwardSnapsToTheRailAndThenHidesTheList() {
        let start = SplitState(preferredWidth: 380)
        #expect(start.dragged(by: -210, in: duo).mode == .expanded)
        let rail = start.dragged(by: -211, in: duo)
        #expect(rail.mode == .rail && rail.width(in: duo) == SplitState.railWidth)
        #expect(rail.preferredWidth == 380)
        #expect(start.dragged(by: -340, in: duo).mode == .rail)
        let hidden = start.dragged(by: -341, in: duo)
        #expect(hidden.mode == .collapsed && hidden.width(in: duo) == 0)
        #expect(hidden.listWidth(in: duo) == 380)
        #expect(hidden.toggled() == start)
        #expect(start.dragged(by: -100, in: duo).width(in: duo) == 280, "The finger came back")
    }

    @Test func dragFromTheRailGoesBothWays() {
        let rail = SplitState(preferredWidth: 380, isRail: true)
        #expect(rail.dragged(by: 89, in: duo) == rail)
        #expect(rail.dragged(by: 90, in: duo) == SplitState(preferredWidth: 220))
        #expect(rail.dragged(by: 220, in: duo) == SplitState(preferredWidth: 300))
        #expect(rail.dragged(by: -40, in: duo) == rail)
        let hidden = rail.dragged(by: -41, in: duo)
        #expect(hidden.mode == .collapsed)
        #expect(hidden.dragged(by: 44, in: duo) == rail, "It comes back as the rail it was")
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

    @Test func toggleBringsTheRailBackWithTheWidthOfTheFullList() {
        let rail = SplitState(preferredWidth: 380, isRail: true)
        #expect(rail.toggled().mode == .collapsed)
        #expect(rail.toggled().listWidth(in: duo) == SplitState.railWidth, "Its rows stay as is")
        #expect(rail.toggled().toggled() == rail)
        #expect(rail.expanded() == SplitState(preferredWidth: 380))
        #expect(rail.toggled().expanded().mode == .expanded)
    }

    @Test func stepsGoThroughEveryModeAndBack() {
        var split = SplitState(preferredWidth: 270)
        var widths: [CGFloat] = []
        for wider in [false, false, false, false, false, true, true, true, true] {
            split = split.stepped(wider: wider, in: duo)
            widths.append(split.width(in: duo))
        }
        #expect(widths == [230, 220, 80, 0, 0, 80, 220, 260, 300])
        #expect(SplitState(preferredWidth: 440).stepped(wider: true, in: duo).width(in: duo) == 440)
        let tight = SplitState(preferredWidth: 440).stepped(wider: false, in: 760)
        #expect(tight.width(in: 760) == 320, "From the width that shows")
    }

    @Test(arguments: [(CGFloat(9), CGFloat(220)), (9_000, 440), (.nan, 381), (.infinity, 381)])
    func savedWidthIsChecked(saved: CGFloat, width: CGFloat) {
        #expect(SplitState(preferredWidth: saved).width(in: duo) == width)
    }

    @Test func everyStateSurvivesALaunch() throws {
        try withDefaults { defaults in
            #expect(SplitState(defaults: defaults) == SplitState())
            for width in [nil, CGFloat(220), 381, 440] {
                for isRail in [false, true] {
                    for isCollapsed in [false, true] {
                        let split = SplitState(
                            preferredWidth: width, isRail: isRail, isCollapsed: isCollapsed)
                        split.save(to: defaults)
                        #expect(SplitState(defaults: defaults) == split)
                    }
                }
            }
        }
    }

    @Test func settingsOfAnOlderVersionStay() throws {
        try withDefaults { defaults in
            defaults.set(300.0, forKey: "chatListWidth")
            defaults.set(true, forKey: "chatListHidden")
            #expect(
                SplitState(defaults: defaults)
                    == SplitState(preferredWidth: 300, isCollapsed: true))
        }
    }

    @Test func damagedSettingsFallBack() throws {
        try withDefaults { defaults in
            for key in ["chatListWidth", "chatListRail", "chatListHidden"] {
                defaults.set("damaged", forKey: key)
            }
            #expect(SplitState(defaults: defaults) == SplitState())
            defaults.set(9_000.0, forKey: "chatListWidth")
            #expect(SplitState(defaults: defaults).width(in: duo) == 440)
        }
    }

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let name = "SplitStateTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }
}

@MainActor
@Suite struct SplitModelTests {
    @Test func onlyAChangeIsSaved() {
        var saved: [SplitState] = []
        let model = ShellModel(
            isCoreLinked: true, requiresAuthentication: false, saveSplit: { saved.append($0) },
            backend: FakeBackend(), authenticate: { true }, images: FakeImages())
        #expect(saved.isEmpty)
        model.split = model.split.toggled()
        model.split = SplitState(isCollapsed: true)
        #expect(saved == [SplitState(isCollapsed: true)])
    }

    @Test func railShowsAllChats() {
        let model = ShellModel(backend: FakeBackend())
        model.query = "ann"
        model.filter = .groups
        model.split = SplitState(preferredWidth: 300)
        #expect(model.query == "ann" && model.filter == .groups)
        model.split = SplitState(preferredWidth: 300, isRail: true)
        #expect(model.query.isEmpty && model.filter == .all)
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
