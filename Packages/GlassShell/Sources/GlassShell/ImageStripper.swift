// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(ImageIO)
    import Foundation
    import GlassCore
    import ImageIO
    import UniformTypeIdentifiers

    /// Makes pictures again from their pixels, turned the right way up. Neither the Exif, GPS, and
    /// maker records nor an embedded thumbnail get through.
    public struct ImageStripper: ImageCleaner {
        public init() {}

        public func cleanFile(at url: URL, into copy: URL) async throws -> ImageFormat? {
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            // The coordinator blocks its thread while a cloud provider fetches the file.
            return try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    var result: Result<ImageFormat?, any Error>?
                    var problem: NSError?
                    NSFileCoordinator().coordinate(readingItemAt: url, error: &problem) { file in
                        result = Result { try Self.clean(file, into: copy) }
                    }
                    continuation.resume(
                        with: result ?? .failure(problem ?? CocoaError(.fileReadUnknown)))
                }
            }
        }

        @concurrent
        public func cleanPhoto(_ data: Data) async throws -> CleanImage {
            guard let source = CGImageSourceCreateWithData(data as CFData, Self.uncached) else {
                throw ChatFailure.unreadableFile
            }
            let header = Header(source)
            return try Self.encode(
                source, header,
                ImageRule.photoAttempts(isPNG: header.isPNG, hasAlpha: header.hasAlpha),
                atMost: ImageRule.photoBytes)
        }

        /// A pasted picture in a format and size the core reads. Nil for anything but a still image,
        /// which goes as a file.
        @concurrent
        static func photo(_ data: Data) async throws -> Data? {
            guard let source = CGImageSourceCreateWithData(data as CFData, uncached) else {
                return nil
            }
            let header = Header(source)
            guard let type = header.type,
                ImageRule.needsCleaning(type: type, frames: CGImageSourceGetCount(source))
            else { return nil }
            if ImageRule.coreReads(type: type, side: header.side) { return data }
            return try await ImageStripper().cleanPhoto(data).data
        }

        private static func clean(_ file: URL, into copy: URL) throws -> ImageFormat? {
            guard let source = CGImageSourceCreateWithURL(file as CFURL, uncached) else {
                return nil
            }
            let header = Header(source)
            guard let type = header.type,
                ImageRule.needsCleaning(type: type, frames: CGImageSourceGetCount(source))
            else { return nil }
            let attempt = ImageRule.fileAttempt(isPNG: header.isPNG, hasAlpha: header.hasAlpha)
            let image = try encode(source, header, [attempt], atMost: .max)
            try image.data.write(to: copy, options: .completeFileProtection)
            return image.format
        }

        private struct Header {
            let type: String?
            let hasAlpha: Bool
            /// Longest side. Nil when the file does not say.
            let side: Int?

            var isPNG: Bool { type == UTType.png.identifier }

            init(_ source: CGImageSource) {
                type = CGImageSourceGetType(source) as String?
                let record =
                    CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
                hasAlpha = record?[kCGImagePropertyHasAlpha] as? Bool ?? false
                let sides = [kCGImagePropertyPixelWidth, kCGImagePropertyPixelHeight]
                side = sides.compactMap { record?[$0] as? Int }.max()
            }
        }

        private static var uncached: CFDictionary {
            [kCGImageSourceShouldCache: false] as CFDictionary
        }

        private static func encode(
            _ source: CGImageSource, _ header: Header, _ attempts: [ImageRule.Attempt],
            atMost limit: Int
        ) throws -> CleanImage {
            var decoded: (pixels: Int, image: CGImage)?
            for attempt in attempts {
                try Task.checkCancellation()
                let pixels = min(header.side ?? attempt.pixels, attempt.pixels)
                if decoded?.pixels != pixels {
                    decoded = ImagePicture.thumbnail(source, pixels: pixels).map { (pixels, $0) }
                }
                guard let image = decoded?.image else { throw ChatFailure.unreadableFile }
                let data = try PhotoReader.encoded(
                    image, as: attempt.format == .png ? .png : .jpeg, quality: attempt.quality)
                if data.count <= limit { return CleanImage(data: data, format: attempt.format) }
            }
            throw ChatFailure.fileTooLarge
        }
    }
#endif
