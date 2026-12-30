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
            let options =
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: pixels,
                ] as CFDictionary
            guard let source = CGImageSourceCreateWithData(data as CFData, whole) else {
                return nil
            }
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

    enum PhotoReader {
        /// The bytes of a picked photo as JPEG or PNG, the two formats the core reads.
        static func read(_ item: PhotosPickerItem) async throws -> Data {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                throw ChatFailure.unreadableFile
            }
            if data.starts(with: [0xFF, 0xD8]) || data.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
                return data
            }
            guard let image = ImagePicture.thumbnail(data, pixels: ShellModel.screenPixels) else {
                throw ChatFailure.unreadableFile
            }
            return try encoded(image, as: .jpeg)
        }

        #if os(iOS)
            /// A photo from the camera, turned the right way up.
            @concurrent
            static func read(_ image: UIImage) async throws -> Data {
                guard let data = image.jpegData(compressionQuality: 1),
                    let upright = ImagePicture.thumbnail(data, pixels: ShellModel.screenPixels)
                else { throw ChatFailure.unreadableFile }
                return try encoded(upright, as: .jpeg)
            }
        #endif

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
            let isOpaque = [.none, .noneSkipFirst, .noneSkipLast].contains(square.alphaInfo)
            return try encoded(square, as: isOpaque ? .jpeg : .png)
        }

        /// The core shrinks it further, to what fits into a profile.
        private static let squareSource = 1_024

        static func encoded(_ image: CGImage, as type: UTType) throws -> Data {
            let result = NSMutableData()
            guard
                let target = CGImageDestinationCreateWithData(
                    result, type.identifier as CFString, 1, nil)
            else { throw ChatFailure.unreadableFile }
            CGImageDestinationAddImage(target, image, nil)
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
