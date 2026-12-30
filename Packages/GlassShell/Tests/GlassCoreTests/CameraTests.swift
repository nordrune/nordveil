// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

private func lens(_ factors: ClosedRange<Double>, _ multiplier: Double) -> CameraLens {
    CameraLens(
        isFront: false, canFlip: true, hasFlash: true, hasTorch: false, factors: factors,
        multiplier: multiplier)
}

@Suite struct CameraTests {
    @Test func zoomCountsFromTheMainLens() {
        let back = lens(1...246, 0.5)
        #expect(back.zoomRange == 0.5...10)
        #expect(back.zoom(0.1) == 0.5 && back.zoom(3) == 3 && back.zoom(99) == 10)
        #expect(lens(1...4, 1).zoomRange == 1...4)
        #expect(lens(20...30, 1).zoomRange == 20...20, "Never an empty range")
    }

    @Test func zoomIsReadable() {
        let posix = Locale(identifier: "en_US_POSIX")
        #expect(
            CameraLens.label(1, locale: posix) == "1×"
                && CameraLens.label(2.34, locale: posix) == "2.3×")
    }

    @Test func lightDependsOnTheMode() {
        #expect(lens(1...2, 1).hasLight(for: .photo) && !lens(1...2, 1).hasLight(for: .video))
    }

    @Test func flashGoesRound() {
        #expect(CameraFlash.auto.next.next.next == .auto)
        #expect(Set(CameraFlash.allCases.map(\.symbol)).count == 3)
    }
}
