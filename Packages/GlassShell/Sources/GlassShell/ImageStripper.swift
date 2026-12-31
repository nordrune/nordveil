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
        public func cleanPhoto(_ data: Data, isFullSize: Bool) async throws -> CleanImage {
            guard let source = CGImageSourceCreateWithData(data as CFData, Self.uncached) else {
                throw ChatFailure.unreadableFile
            }
            let header = Header(source)
            let attempts =
                isFullSize
                ? ImageRule.photoAttempts(isPNG: header.isPNG, hasAlpha: header.hasAlpha)
                : ImageRule.standardAttempts(
                    isPNG: header.isPNG, hasAlpha: header.hasAlpha, bytes: data.count)
            return try Self.encode(
                source, header, attempts,
                atMost: isFullSize ? ImageRule.photoBytes : ImageRule.standardBytes)
        }

        /// Whether a pasted picture goes as a photo. Anything but a still image goes as a file.
        static func isPhoto(_ data: Data) -> Bool {
            guard let source = CGImageSourceCreateWithData(data as CFData, uncached),
                let type = CGImageSourceGetType(source) as String?
            else { return false }
            return ImageRule.needsCleaning(type: type, frames: CGImageSourceGetCount(source))
        }

        /// The same for a file, from its size and header alone.
        static func isPhoto(at file: URL) -> Bool {
            guard let bytes = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                let source = CGImageSourceCreateWithURL(file as CFURL, uncached),
                let type = CGImageSourceGetType(source) as String?
            else { return false }
            return ImageRule.isPhoto(
                type: type, frames: CGImageSourceGetCount(source), bytes: Int64(bytes))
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
                hasAlpha =
                    record?[kCGImagePropertyHasAlpha] as? Bool == true && Self.isClear(source)
                let sides = [kCGImagePropertyPixelWidth, kCGImagePropertyPixelHeight]
                side = sides.compactMap { record?[$0] as? Int }.max()
            }

            /// Screenshots have room for transparency and use none. As a PNG they would have to get
            /// smaller, so the pixels decide.
            private static func isClear(_ source: CGImageSource) -> Bool {
                guard let image = ImagePicture.thumbnail(source, pixels: 1_024) else { return true }
                guard image.hasAlphaChannel else { return false }
                guard
                    let canvas = CGContext(
                        data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                        bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
                else { return true }
                canvas.draw(
                    image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                return withExtendedLifetime(canvas) {
                    guard let data = canvas.data else { return true }
                    let bytes = UnsafeRawBufferPointer(
                        start: data, count: image.width * image.height * 4)
                    return stride(from: 0, to: bytes.count, by: 4).contains { bytes[$0] < 255 }
                }
            }
        }

        private static var uncached: CFDictionary {
            [kCGImageSourceShouldCache: false] as CFDictionary
        }

        private static func encode(
            _ source: CGImageSource, _ header: Header, _ attempts: [ImageRule.Attempt],
            atMost limit: Int
        ) throws -> CleanImage {
            var decoded: (pixels: Int, format: ImageFormat, image: CGImage)?
            let fit = try ImageRule.firstFit(ImageRule.bounded(attempts, to: header.side)) {
                attempt -> CleanImage? in
                try Task.checkCancellation()
                if decoded?.pixels != attempt.pixels || decoded?.format != attempt.format {
                    let picture = ImagePicture.thumbnail(source, pixels: attempt.pixels)
                    decoded = (attempt.format == .jpeg ? picture?.flattened() : picture).map {
                        (attempt.pixels, attempt.format, $0)
                    }
                }
                guard let image = decoded?.image else { throw ChatFailure.unreadableFile }
                let data = try PhotoReader.encoded(
                    image, as: attempt.format == .png ? .png : .jpeg, quality: attempt.quality)
                return data.count <= limit ? CleanImage(data: data, format: attempt.format) : nil
            }
            guard let fit else { throw ChatFailure.fileTooLarge }
            return fit
        }
    }
#endif
