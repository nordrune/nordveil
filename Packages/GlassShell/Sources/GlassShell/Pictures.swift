// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import CoreTransferable
    import GlassCore
    import ImageIO
    import PhotosUI
    import SwiftUI
    import UniformTypeIdentifiers

    /// The decoded form the model keeps.
    public final class ImagePicture: DecodedPicture {
        let image: CGImage

        init(_ image: CGImage) { self.image = image }

        /// Never decodes at more than the asked size, so a hostile picture cannot fill the memory.
        @Sendable
        public static func decode(_ data: Data, pixels: Int) -> (any DecodedPicture)? {
            thumbnail(data, pixels: pixels).map(ImagePicture.init)
        }

        fileprivate static func thumbnail(_ data: Data, pixels: Int) -> CGImage? {
            let whole = [kCGImageSourceShouldCache: false] as CFDictionary
            return CGImageSourceCreateWithData(data as CFData, whole)
                .flatMap { thumbnail($0, pixels: pixels) }
        }

        /// The whole picture, upright and never enlarged. `Always` passes over the small picture in
        /// the file, which can be cropped.
        static func thumbnail(_ source: CGImageSource, pixels: Int) -> CGImage? {
            let options =
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: pixels,
                ] as CFDictionary
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
        }

        /// Width over height from the header alone, so a bubble has its size before the picture.
        static func aspect(of data: Data) -> CGFloat? {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                let header = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                let width = header[kCGImagePropertyPixelWidth] as? CGFloat,
                let height = header[kCGImagePropertyPixelHeight] as? CGFloat, width > 0, height > 0
            else { return nil }
            return width / height
        }
    }

    extension CGImage {
        /// Its pixels can still all be opaque.
        var hasAlphaChannel: Bool {
            ![.none, .noneSkipFirst, .noneSkipLast].contains(alphaInfo)
        }

        /// On white, because a JPEG would show what is clear as black. Nil without the memory for it.
        func flattened() -> CGImage? {
            guard hasAlphaChannel else { return self }
            let spaces = [colorSpace, CGColorSpace(name: CGColorSpace.sRGB)].compactMap(\.self)
            // Bitmaps cannot be made in every color space that a picture can have.
            let canvas = spaces.lazy.filter { $0.model == .rgb }.compactMap { space in
                CGContext(
                    data: nil, width: self.width, height: self.height, bitsPerComponent: 8,
                    bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            }.first
            guard let canvas else { return nil }
            let whole = CGRect(x: 0, y: 0, width: width, height: height)
            canvas.setFillColor(CGColor(gray: 1, alpha: 1))
            canvas.fill(whole)
            canvas.draw(self, in: whole)
            return canvas.makeImage()
        }
    }

    enum PhotoReader {
        /// The original of a picked photo, for `ImageCleaner`.
        static func read(_ item: PhotosPickerItem) async throws -> Data {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                throw ChatFailure.unreadableFile
            }
            return data
        }

        /// The middle of a picked photo for a profile. Other apps stretch what is not square.
        static func readSquare(_ item: PhotosPickerItem) async throws -> Data {
            guard let data = try await item.loadTransferable(type: Data.self),
                let image = ImagePicture.thumbnail(data, pixels: squareSource)
            else { throw ChatFailure.unreadableFile }
            let side = min(image.width, image.height)
            let middle = CGRect(
                x: (image.width - side) / 2, y: (image.height - side) / 2, width: side, height: side
            )
            guard let square = image.cropping(to: middle) else { throw ChatFailure.unreadableFile }
            return try encoded(square, as: square.hasAlphaChannel ? .png : .jpeg)
        }

        /// The core shrinks it further, to what fits into a profile.
        private static let squareSource = 1_024

        /// Writes no metadata. `quality` is from 0 to 1.
        static func encoded(
            _ image: CGImage, as type: UTType, quality: Double? = nil
        ) throws -> Data {
            let result = NSMutableData()
            guard
                let target = CGImageDestinationCreateWithData(
                    result, type.identifier as CFString, 1, nil)
            else { throw ChatFailure.unreadableFile }
            let options = quality.map {
                [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary
            }
            CGImageDestinationAddImage(target, image, options)
            guard CGImageDestinationFinalize(target) else { throw ChatFailure.unreadableFile }
            return result as Data
        }
    }

    /// Goes to the share sheet from memory, without a file of ours.
    struct SharedPhoto: Transferable {
        let data: Data
        let name: String

        private var isPNG: Bool { data.starts(with: [0x89]) }

        static var transferRepresentation: some TransferRepresentation {
            DataRepresentation(exportedContentType: .png) { $0.data }
                .exportingCondition { $0.isPNG }
                .suggestedFileName { $0.name }
            DataRepresentation(exportedContentType: .jpeg) { $0.data }
                .exportingCondition { !$0.isPNG }
                .suggestedFileName { $0.name }
        }
    }

    struct PictureImage: View {
        let picture: any DecodedPicture

        var body: some View {
            if let picture = picture as? ImagePicture {
                Image(decorative: picture.image, scale: 1).resizable()
            }
        }
    }
#endif
