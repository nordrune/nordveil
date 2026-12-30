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
            let result = NSMutableData()
            guard let image = ImagePicture.thumbnail(data, pixels: ShellModel.screenPixels),
                let target = CGImageDestinationCreateWithData(
                    result, UTType.jpeg.identifier as CFString, 1, nil)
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
