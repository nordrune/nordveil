// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// What a video is before it is made smaller.
public struct VideoSource: Equatable, Sendable {
    public struct Sound: Equatable, Sendable {
        public let channels: Int
        public let sampleRate: Double

        public init(channels: Int, sampleRate: Double) {
            self.channels = channels
            self.sampleRate = sampleRate
        }
    }

    /// In pixels, as it is shown and not as it is stored.
    let width: Double
    let height: Double
    /// Zero when the file does not say.
    let frameRate: Double
    /// Bits per second of the picture alone. Zero when the file does not say.
    let bitRate: Double
    let seconds: Double
    let sound: Sound?

    public init(
        width: Double, height: Double, frameRate: Double, bitRate: Double, seconds: Double,
        sound: Sound?
    ) {
        self.width = width
        self.height = height
        self.frameRate = frameRate
        self.bitRate = bitRate
        self.seconds = seconds
        self.sound = sound
    }
}

/// How a video is sent: H.264 and AAC, which every app plays, in at most 720p.
public struct VideoPlan: Equatable, Sendable {
    public struct Sound: Equatable, Sendable {
        public let channels: Int
        public let sampleRate: Int
        public let bitRate: Int
    }

    private struct Size {
        let long: Double
        let short: Double
        /// Bits per second at 30 pictures, when all of this size is used.
        let bitRate: Double
    }

    /// A video that is too long for the first takes the next.
    private static let sizes = [
        Size(long: 1_280, short: 720, bitRate: 2_000_000),
        Size(long: 960, short: 540, bitRate: 1_200_000),
        Size(long: 640, short: 360, bitRate: 600_000),
    ]
    /// The part of its bits a size can do without before the next smaller one looks better.
    private static let thrift = 0.6
    private static let minimumBitRate = 200_000.0
    /// Leaves room for the container, and for an encoder that misses its average.
    private static let fill = 0.9
    private static let maximumFrameRate = 30.0

    /// Even numbers, because the color has half of the resolution.
    public let width: Int
    public let height: Int
    public let frameRate: Int
    public let bitRate: Int
    public let sound: Sound?

    /// Throws for a video that would not fit into `limit` bytes in any size.
    public init(_ source: VideoSource, limit: Int64 = MessageFile.sizeLimit) throws {
        guard source.width.isFinite, source.height.isFinite, source.width >= 1, source.height >= 1,
            source.seconds > 0, source.seconds.isFinite
        else { throw ChatFailure.unreadableFile }
        sound = source.sound.map(Self.sound)
        frameRate = Self.frameRate(source.frameRate)
        let room =
            Double(limit) * Self.fill * 8 / max(1, source.seconds) - Double(sound?.bitRate ?? 0)
        guard let size = Self.sizes.first(where: { $0.bitRate * Self.thrift <= room }) else {
            throw ChatFailure.fileTooLarge
        }
        let long = max(source.width, source.height)
        let short = min(source.width, source.height)
        let scale = min(1, size.long / long, size.short / short)
        width = Self.even(source.width, scale)
        height = Self.even(source.height, scale)
        // Neighbors look alike, so half of the pixels need more than half of the bits.
        let part =
            Double(width * height * frameRate) / (size.long * size.short * Self.maximumFrameRate)
        var bits = size.bitRate * pow(part, 0.75)
        // More would only keep the faults of the original. One in HEVC needs more bits in H.264.
        if source.bitRate > 0 { bits = min(bits, source.bitRate * 1.5) }
        bitRate = Int(min(max(bits, Self.minimumBitRate), room))
    }

    /// Never larger than the original.
    private static func even(_ side: Double, _ scale: Double) -> Int {
        max(2, 2 * Int(min((side * scale / 2).rounded(), (side / 2).rounded(.down))))
    }

    /// Leaves out every other picture, or more, so that what stays is evenly spaced. A camera in the
    /// dark counts a little less than 30, and gets all of it.
    private static func frameRate(_ rate: Double) -> Int {
        guard rate.isFinite, rate >= 1 else { return Int(maximumFrameRate) }
        let kept = rate / max(1, (rate / (maximumFrameRate + 0.5)).rounded(.up))
        return kept > 25.5 ? Int(maximumFrameRate) : Int((kept - 0.05).rounded(.up))
    }

    private static func sound(_ source: VideoSource.Sound) -> Sound {
        let isStereo = source.channels > 1
        // AAC allows these bit rates at both sample rates, and not at the low ones.
        return Sound(
            channels: isStereo ? 2 : 1, sampleRate: source.sampleRate == 44_100 ? 44_100 : 48_000,
            bitRate: isStereo ? 96_000 : 64_000)
    }
}
