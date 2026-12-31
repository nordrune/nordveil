// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

private func source(
    _ width: Double, _ height: Double, rate: Double = 30, bits: Double = 0, seconds: Double = 10,
    sound: VideoSource.Sound? = nil
) -> VideoSource {
    VideoSource(
        width: width, height: height, frameRate: rate, bitRate: bits, seconds: seconds,
        sound: sound)
}

@Suite struct VideoPlanTests {
    @Test(arguments: [
        (1_920.0, 1_080.0, 1_280, 720), (1_080, 1_920, 720, 1_280), (3_840, 2_160, 1_280, 720),
        (1_280, 720, 1_280, 720), (1_440, 1_080, 960, 720), (1_080, 1_080, 720, 720),
        (1_920, 804, 1_280, 536), (640, 480, 640, 480), (321, 241, 320, 240), (1, 1, 2, 2),
    ])
    func fitsInto720pAndNeverGrows(width: Double, height: Double, to wide: Int, _ high: Int) throws
    {
        let plan = try VideoPlan(source(width, height))
        #expect(plan.width == wide && plan.height == high)
    }

    @Test(arguments: [
        (30.0, 30), (29.97, 30), (60, 30), (59.94, 30), (240, 30), (50, 25), (25, 25), (24, 24),
        (23.976, 24), (28.7, 30), (15, 15), (0, 30), (.nan, 30), (.infinity, 30),
    ])
    func dropsPicturesEvenly(rate: Double, kept: Int) throws {
        #expect(try VideoPlan(source(1_280, 720, rate: rate)).frameRate == kept)
    }

    @Test func bitsFollowThePictureAndTheOriginal() throws {
        #expect(try VideoPlan(source(1_920, 1_080, bits: 16_000_000)).bitRate == 2_000_000)
        let small = try VideoPlan(source(640, 480)).bitRate
        #expect(small > 2_000_000 / 3 && small < 1_200_000)
        #expect(try VideoPlan(source(1_280, 720, bits: 800_000)).bitRate == 1_200_000)
        #expect(try VideoPlan(source(1_280, 720, bits: 20_000)).bitRate == 200_000)
    }

    @Test(arguments: [
        (VideoSource.Sound(channels: 2, sampleRate: 44_100), 2, 44_100, 96_000),
        (.init(channels: 1, sampleRate: 48_000), 1, 48_000, 64_000),
        (.init(channels: 4, sampleRate: 96_000), 2, 48_000, 96_000),
        (.init(channels: 1, sampleRate: 8_000), 1, 48_000, 64_000),
    ])
    func soundIsWhatAACTakes(sound: VideoSource.Sound, channels: Int, rate: Int, bits: Int) throws {
        let plan = try #require(try VideoPlan(source(1_280, 720, sound: sound)).sound)
        #expect(plan.channels == channels && plan.sampleRate == rate && plan.bitRate == bits)
    }

    @Test func silentVideoStaysSilent() throws {
        #expect(try VideoPlan(source(1_280, 720)).sound == nil)
    }

    @Test(arguments: [60.0, 600, 3_600, 7_200, 14_400])
    func longVideoStaysBelowTheLimit(seconds: Double) throws {
        let stereo = VideoSource.Sound(channels: 2, sampleRate: 48_000)
        let plan = try VideoPlan(source(1_920, 1_080, seconds: seconds, sound: stereo))
        let bytes = Double(plan.bitRate + 96_000) / 8 * seconds
        #expect(bytes <= Double(MessageFile.sizeLimit) * 0.91)
        #expect((plan.height == 720) == (seconds <= 3_600))
        if seconds <= 3_600 { #expect(plan.bitRate == 2_000_000) }
    }

    @Test func hopelessVideoIsRefused() {
        #expect(throws: ChatFailure.fileTooLarge) {
            try VideoPlan(source(1_280, 720, seconds: 90_000))
        }
        for seconds in [0, .nan, .infinity] {
            #expect(throws: ChatFailure.unreadableFile) {
                try VideoPlan(source(1_280, 720, seconds: seconds))
            }
        }
        #expect(throws: ChatFailure.unreadableFile) { try VideoPlan(source(0, 0)) }
        #expect(throws: ChatFailure.unreadableFile) { try VideoPlan(source(.infinity, 720)) }
        #expect(throws: ChatFailure.unreadableFile) { try VideoPlan(source(1_280, .infinity)) }
    }
}
