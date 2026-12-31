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
        contrast([first, first, first], [second, second, second])
    }

    /// WCAG contrast of two colours in red, green, and blue.
    private func contrast(_ first: [Double], _ second: [Double]) -> Double {
        func luminance(_ colour: [Double]) -> Double {
            zip(colour, [0.2126, 0.7152, 0.0722]).reduce(0) { sum, part in
                let (value, weight) = part
                let linear = value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
                return sum + linear * weight
            }
        }
        let (low, high) = (
            min(luminance(first), luminance(second)), max(luminance(first), luminance(second))
        )
        return (high + 0.05) / (low + 0.05)
    }

    private func blend(_ top: [Double], _ opacity: Double, over below: [Double]) -> [Double] {
        zip(top, below).map { $0 * opacity + $1 * (1 - opacity) }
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

    @Test(arguments: traits)
    func smallTextStaysReadableInBubbles(traits: SurfaceTraits) {
        let text = [Double](repeating: traits.isDark ? 1 : 0, count: 3)
        let canvas = [Double](repeating: traits.canvas, count: 3)
        // The system blue of both appearances, without and with increased contrast.
        let blues: [[Double]] = [[0, 136, 255], [0, 145, 255], [30, 110, 244], [92, 184, 255]]
            .map { blue in blue.map { $0 / 255 } }
        let own = blues.map { blend($0, traits.ownBubble, over: canvas) }
        for bubble in own + [[Double](repeating: traits.raised, count: 3)] {
            #expect(contrast(blend(text, traits.detail, over: bubble), bubble) >= 4.5)
        }
    }

    @Test(arguments: traits)
    func colouredTextStaysReadableInBubbles(traits: SurfaceTraits) {
        let canvas = [Double](repeating: traits.canvas, count: 3)
        let blues: [[Double]] = [[0, 136, 255], [0, 145, 255], [30, 110, 244], [92, 184, 255]]
            .map { blue in blue.map { $0 / 255 } }
        let bubbles =
            blues.map { blend($0, traits.ownBubble, over: canvas) }
            + [[Double](repeating: traits.raised, count: 3)]
        for ink in TextInk.allCases {
            let shade = ink.shade(isDark: traits.isDark)
            let primary = [Double](repeating: traits.isDark ? 1 : 0, count: 3)
            let washed = bubbles.map { blend(primary, GlassTint.text, over: $0) }
            for ground in bubbles + washed {
                #expect(contrast([shade.red, shade.green, shade.blue], ground) >= 4.5, "\(ink)")
            }
        }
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
