// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

public enum ImageFormat: Hashable, Sendable {
    case jpeg
    case png
}

/// A picture made again from its pixels, so nothing the camera wrote about it is left.
public struct CleanImage: Equatable, Sendable {
    public let data: Data
    public let format: ImageFormat

    public init(data: Data, format: ImageFormat) {
        self.data = data
        self.format = format
    }
}

/// Takes everything but the pixels out of pictures. The app passes it in, because this package has
/// no image types.
public protocol ImageCleaner: Sendable {
    /// Writes a still image upright and without metadata into `copy`. Nil when the file is anything
    /// else, which then goes as it is. Throws for an image it cannot read, because that could hold a
    /// place.
    func cleanFile(at url: URL, into copy: URL) async throws -> ImageFormat?
    /// A photo for `FileBackend.stagePhoto`, made from the original in one step. Without
    /// `isFullSize` it is no larger than `ImageRule.standardBytes`.
    func cleanPhoto(_ data: Data, isFullSize: Bool) async throws -> CleanImage
}

/// What `ImageCleaner` decides from the header of a file, and how it writes the picture.
public enum ImageRule {
    /// Upstream's Android app and the core refuse pictures with a side above 4320.
    static let photoPixels = 4_096
    static let filePixels = 8_192
    /// Leaves room below what this app still opens as a photo.
    public static let photoBytes = Int(MessageFile.photoLimit / 10 * 9)
    /// The limit of upstream's apps. With the name, the length, and the seal it fills one chunk of
    /// 256 KiB on the file servers, and every app fetches it without asking.
    public static let standardBytes = 261_120

    public struct Attempt: Hashable, Sendable {
        public let format: ImageFormat
        /// From 0 to 1, only for JPEG.
        public let quality: Double?
        /// Longest side. A smaller picture keeps its size.
        public let pixels: Int

        static func jpeg(_ quality: Double, _ pixels: Int) -> Attempt {
            Attempt(format: .jpeg, quality: quality, pixels: pixels)
        }

        static func png(_ pixels: Int) -> Attempt {
            Attempt(format: .png, quality: nil, pixels: pixels)
        }
    }

    /// Animations would lose their frames, and drawings their lines. A JPEG has only one picture for
    /// people, and what follows it is a depth map or the like.
    public static func needsCleaning(type: String, frames: Int) -> Bool {
        switch type {
        case "com.adobe.pdf", "public.svg-image": false
        case "public.jpeg": true
        default: frames <= 1
        }
    }

    /// Whether a picture on disk goes as a photo, which is read into memory as a whole. Others stay
    /// on disk and go as files.
    public static func isPhoto(type: String, frames: Int, bytes: Int64) -> Bool {
        bytes <= MessageFile.photoLimit && needsCleaning(type: type, frames: frames)
    }

    /// Someone who sends a picture as a file wants all of it, so this stays above the best photo.
    public static func fileAttempt(isPNG: Bool, hasAlpha: Bool) -> Attempt {
        isPNG || hasAlpha ? .png(filePixels) : .jpeg(0.9, filePixels)
    }

    /// In the order to try them, until one is no larger than `photoBytes`. The last one always is.
    public static func photoAttempts(isPNG: Bool, hasAlpha: Bool) -> [Attempt] {
        if hasAlpha { return [photoPixels, 2_896, 2_048, 1_448].map(Attempt.png) }
        let photos = [0.84, 0.76, 0.65, 0.5].map { Attempt.jpeg($0, photoPixels) }
        return isPNG ? [.png(photoPixels)] + photos : photos
    }

    /// In the order to try them, until one is no larger than `standardBytes`. The last one always is.
    /// `bytes` is the size of the original.
    ///
    /// A picture with fewer pixels looks better than one with a quality below `fair`, so the size
    /// goes down first. Screenshots, and pictures that are small already, may fit as they are, and
    /// their text would suffer most from a smaller size.
    ///
    /// Transparency stays while a PNG fits at a size that can still be read. After that it goes, and
    /// the picture becomes a JPEG on white, because one clear pixel is not worth the text.
    public static func standardAttempts(isPNG: Bool, hasAlpha: Bool, bytes: Int) -> [Attempt] {
        let mayFit = bytes <= 2 * standardBytes
        let jpegSides = (isPNG || mayFit ? [photoPixels, 2_880, 2_432] : []) + photoSides
        if hasAlpha {
            let clear = (mayFit ? [photoPixels] : []) + [2_048]
            return clear.map(Attempt.png) + jpegs(jpegSides)
        }
        return (isPNG && mayFit ? [.png(photoPixels)] : []) + jpegs(jpegSides)
    }

    private static let photoSides = [2_048, 1_792, 1_600, 1_440, 1_280, 1_152, 1_024]

    /// Every fair quality of each side, and then two that always fit.
    private static func jpegs(_ sides: [Int]) -> [Attempt] {
        sides.flatMap { side in
            stride(from: 90, through: fair, by: -2).map { .jpeg(Double($0) / 100, side) }
        } + [.jpeg(0.5, 1_024), .jpeg(0.5, 640)]
    }

    /// Percent.
    private static let fair = 66

    /// Clamps every attempt to `side` when known and drops duplicates while keeping order.
    public static func bounded(_ attempts: [Attempt], to side: Int?) -> [Attempt] {
        guard let side, side > 0 else { return attempts }
        var seen: Set<Attempt> = []
        return attempts.compactMap { attempt in
            let clamped = Attempt(
                format: attempt.format, quality: attempt.quality,
                pixels: min(side, attempt.pixels))
            return seen.insert(clamped).inserted ? clamped : nil
        }
    }

    /// The first attempt that `make` has a result for. Fewer calls than one for each, because a lower
    /// quality of the same size always takes fewer bytes.
    public static func firstFit<Result>(
        _ attempts: [Attempt], _ make: (Attempt) throws -> Result?
    ) rethrows -> Result? {
        var rest = attempts[...]
        while let top = rest.first {
            let group = rest.prefix { $0.format == top.format && $0.pixels == top.pixels }
            rest = rest.dropFirst(group.count)
            if let best = try make(top) { return best }
            var (tooLarge, fitting) = (group.startIndex, group.endIndex - 1)
            guard fitting > tooLarge, var found = try make(group[fitting]) else { continue }
            while fitting - tooLarge > 1 {
                let middle = (tooLarge + fitting) / 2
                if let better = try make(group[middle]) {
                    (found, fitting) = (better, middle)
                } else {
                    tooLarge = middle
                }
            }
            return found
        }
        return nil
    }
}

/// The bytes a photo in the composer is made of. They are read once and serve both sizes.
@MainActor
final class PhotoSource {
    private let read: @Sendable () async throws -> Data
    private var reading: Task<Data, any Error>?

    init(_ read: @escaping @Sendable () async throws -> Data) { self.read = read }

    /// Reads again after a failure.
    func data() async throws -> Data {
        let task = reading ?? Task { [read] in try await read() }
        reading = task
        do {
            return try await task.value
        } catch {
            if reading == task { reading = nil }
            throw error
        }
    }

    func cancel() { reading?.cancel() }
}
