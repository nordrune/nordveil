// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

@Suite struct AccessibilityTests {
    private static let traits = [false, true].flatMap { isDark in
        [false, true].flatMap { contrast in
            [false, true].map {
                SurfaceTraits(
                    isDark: isDark, hasIncreasedContrast: contrast, reducesTransparency: $0)
            }
        }
    }

    /// WCAG contrast of two greys.
    private func contrast(_ first: Double, _ second: Double) -> Double {
        func luminance(_ grey: Double) -> Double {
            grey <= 0.04045 ? grey / 12.92 : pow((grey + 0.055) / 1.055, 2.4)
        }
        let (low, high) = (min(first, second), max(first, second))
        return (luminance(high) + 0.05) / (luminance(low) + 0.05)
    }

    @Test func everyStatusHasItsOwnShape() {
        #expect(Set(StatusMark.allCases.map(\.symbol)).count == StatusMark.allCases.count)
        let health: [Subscriptions.Health] = [.connected, .partial, .offline, .idle]
        #expect(health.map(\.mark) == [.good, .waiting, .failed, .idle])
        let relays: [ChannelRelay.State] = [.active, .connecting, .failed]
        #expect(relays.map(\.mark) == [.good, .waiting, .failed])
        let routes: [ContactDetails.Route.State] = [.connected, .connecting, .failed, .unknown]
        #expect(routes.map(\.mark) == [.good, .waiting, .failed, .idle])
    }

    @Test func antennaTellsWhetherMessagesArrive() {
        let health: [Subscriptions.Health] = [.connected, .partial, .offline, .idle]
        #expect(Set(health.map(\.antenna)).count == health.count)
    }

    @Test func darkCanvasIsTrueBlack() {
        for traits in Self.traits { #expect(traits.canvas == (traits.isDark ? 0 : 1)) }
    }

    @Test(arguments: traits)
    func textStaysReadableOnRaisedSurfaces(traits: SurfaceTraits) {
        #expect(contrast(traits.isDark ? 1 : 0, traits.raised) >= 7)
        #expect(traits.raised != traits.canvas)
    }

    @Test(arguments: [false, true])
    func increasedContrastSeparatesSurfacesFurther(isDark: Bool) {
        let standard = SurfaceTraits(isDark: isDark)
        let increased = SurfaceTraits(isDark: isDark, hasIncreasedContrast: true)
        #expect(
            contrast(increased.raised, increased.canvas)
                > contrast(standard.raised, standard.canvas))
        #expect(increased.scrim > standard.scrim)
    }

    @Test func scrimIsSolidWithoutTransparency() {
        for traits in Self.traits { #expect((traits.scrim == 1) == traits.reducesTransparency) }
    }

    @Test func namesGetMoreLinesAtAccessibilitySizes() {
        #expect(TextLines.limit(1, isAccessibilitySize: false) == 1)
        #expect(TextLines.limit(1, isAccessibilitySize: true) == 3)
    }

    @Test func touchTargetsGrowAroundTheirCentre() {
        let small = TouchTarget.rect(around: CGRect(x: 10, y: 10, width: 20, height: 24))
        #expect(small == CGRect(x: -2, y: 0, width: 44, height: 44))
        let wide = TouchTarget.rect(around: CGRect(x: 0, y: 0, width: 200, height: 28))
        #expect(wide == CGRect(x: 0, y: -8, width: 200, height: 44))
        let large = CGRect(x: 5, y: 5, width: 60, height: 60)
        #expect(TouchTarget.rect(around: large) == large)
    }

    @Test func onlyAvatarsBesideTextGrow() {
        #expect(
            [0.8, 1, 1.25, 3].map { AvatarSize.scaled(Space.control, by: $0) } == [40, 40, 50, 60])
        for fixed in [AvatarSize.title, AvatarSize.rail, AvatarSize.info] {
            #expect(AvatarSize.scaled(fixed, by: 3) == fixed)
        }
    }

    @Test func voiceSpeedFollowsTheLocale() {
        #expect(VoiceSpeed.faster.label(locale: Locale(identifier: "en_US")) == "1.5x")
        #expect(VoiceSpeed.faster.label(locale: Locale(identifier: "de_DE")) == "1,5x")
        #expect(VoiceSpeed.double.label(locale: Locale(identifier: "de_DE")) == "2x")
    }
}
