// SPDX-License-Identifier: AGPL-3.0-only
#if os(iOS)
    import GlassCore
    import Observation
    import Photos
    import PhotosUI
    import UIKit
    import UniformTypeIdentifiers

    extension LibraryAccess {
        init(_ status: PHAuthorizationStatus) {
            switch status {
            case .notDetermined: self = .unasked
            case .authorized: self = .full
            case .limited: self = .limited
            case .denied, .restricted: self = .none
            @unknown default: self = .none
            }
        }
    }

    /// Reads the photo library. Its calls can block, so none of them runs on the main actor.
    actor PhotoLibrary {
        /// The system's picker shows the rest.
        private static let newest = 300

        /// Made late, because it already reaches for the library.
        private lazy var manager = PHCachingImageManager()
        private var assets: [PHAsset] = []
        private var cached = 0..<0
        private var cachedPixels: CGFloat = 0

        static var access: LibraryAccess {
            LibraryAccess(PHPhotoLibrary.authorizationStatus(for: .readWrite))
        }

        static func ask() async -> LibraryAccess {
            LibraryAccess(await PHPhotoLibrary.requestAuthorization(for: .readWrite))
        }

        /// The newest photos and videos, newest first.
        func recent() -> [RecentItem] {
            let options = PHFetchOptions()
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            options.predicate = NSPredicate(
                format: "mediaType == %d OR mediaType == %d", PHAssetMediaType.image.rawValue,
                PHAssetMediaType.video.rawValue)
            options.fetchLimit = Self.newest
            let found = PHAsset.fetchAssets(with: options)
            stopCaching()
            assets = found.objects(at: IndexSet(integersIn: 0..<found.count))
            return assets.map { asset in
                RecentItem(
                    id: asset.localIdentifier,
                    seconds: asset.mediaType == .video ? Int(asset.duration.rounded()) : nil,
                    date: asset.creationDate)
            }
        }

        private func asset(_ id: RecentItem.ID) throws -> PHAsset {
            let known =
                assets.first { $0.localIdentifier == id }
                ?? PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
            guard let known else { throw LibraryFailure.unreachable }
            return known
        }

        // MARK: Small pictures

        private var small: PHImageRequestOptions {
            let options = PHImageRequestOptions()
            options.deliveryMode = .opportunistic
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = true
            return options
        }

        /// A rough one at once, and then a good one. Ends with the task that reads it.
        func thumbnails(of id: RecentItem.ID, pixels: CGFloat) -> AsyncStream<UIImage> {
            let (pictures, next) = AsyncStream<UIImage>.makeStream(
                bufferingPolicy: .bufferingNewest(1))
            guard let asset = try? asset(id) else {
                next.finish()
                return pictures
            }
            let request = manager.requestImage(
                for: asset, targetSize: CGSize(width: pixels, height: pixels),
                contentMode: .aspectFill, options: small
            ) { @Sendable image, info in
                if let image { next.yield(image) }
                if info?[PHImageResultIsDegradedKey] as? Bool != true { next.finish() }
            }
            next.onTermination = { reason in
                guard case .cancelled = reason else { return }
                Task { await self.cancel(request) }
            }
            return pictures
        }

        private func cancel(_ request: PHImageRequestID) { manager.cancelImageRequest(request) }

        /// Makes the pictures ahead of the scrolling, and forgets the ones far behind it.
        func preheat(_ window: Range<Int>, pixels: CGFloat) {
            let window = window.clamped(to: 0..<assets.count)
            if pixels != cachedPixels { stopCaching() }
            guard window != cached else { return }
            let size = CGSize(width: pixels, height: pixels)
            let old = cached.filter { !window.contains($0) }.map { assets[$0] }
            let new = window.filter { !cached.contains($0) }.map { assets[$0] }
            manager.stopCachingImages(
                for: old, targetSize: size, contentMode: .aspectFill, options: small)
            manager.startCachingImages(
                for: new, targetSize: size, contentMode: .aspectFill, options: small)
            (cached, cachedPixels) = (window, pixels)
        }

        func stopCaching() {
            guard !cached.isEmpty else { return }
            manager.stopCachingImagesForAllAssets()
            cached = 0..<0
        }

        // MARK: Originals

        /// For `ImageCleaner`, which takes the place and the camera out.
        func photo(_ id: RecentItem.ID) async throws -> Data {
            let asset = try asset(id)
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.isNetworkAccessAllowed = true
            return try await PasteLoad.value { load in
                let request = manager.requestImageDataAndOrientation(for: asset, options: options) {
                    @Sendable data, _, _, _ in
                    load.answer {
                        guard let data else { throw LibraryFailure.unreachable }
                        return data
                    }
                }
                let progress = Progress(totalUnitCount: 1)
                progress.cancellationHandler = { Task { await self.cancel(request) } }
                return progress
            }
        }

        /// A protected copy, for `VideoReader`. The caller deletes it.
        func movie(_ id: RecentItem.ID) async throws -> URL {
            let resources = PHAssetResource.assetResources(for: try asset(id))
            // With the edits of the user where there are some.
            guard
                let movie = resources.first(where: { $0.type == .fullSizeVideo })
                    ?? resources.first(where: { $0.type == .video })
            else { throw LibraryFailure.unreachable }
            let kind = UTType(movie.uniformTypeIdentifier)?.preferredFilenameExtension ?? "mov"
            let file = try Captures.create(kind: kind)
            let options = PHAssetResourceRequestOptions()
            options.isNetworkAccessAllowed = true
            do {
                let writer = try ChunkWriter(to: file)
                defer { writer.close() }
                try await PasteLoad<Void>.value { load in
                    let progress = Progress(totalUnitCount: 1)
                    let request = PHAssetResourceManager.default().requestData(
                        for: movie, options: options
                    ) { @Sendable data in
                        guard !writer.append(data) else { return }
                        load.answer { try writer.finish() }
                        progress.cancel()
                    } completionHandler: { @Sendable problem in
                        load.answer {
                            try writer.finish()
                            if problem != nil { throw LibraryFailure.unreachable }
                        }
                    }
                    progress.cancellationHandler = {
                        PHAssetResourceManager.default().cancelDataRequest(request)
                    }
                    // A failed write can cancel before the handler is there.
                    if progress.isCancelled {
                        PHAssetResourceManager.default().cancelDataRequest(request)
                    }
                    return progress
                }
            } catch {
                Captures.remove(file)
                throw error
            }
            return file
        }
    }

    /// The library calls it on a queue of its own.
    private final class LibraryObserver: NSObject, PHPhotoLibraryChangeObserver, Sendable {
        private let onChange: @Sendable () -> Void

        init(onChange: @escaping @Sendable () -> Void) { self.onChange = onChange }

        func photoLibraryDidChange(_ changeInstance: PHChange) { onChange() }
    }

    /// The grid over the composer, and what is marked in it.
    @MainActor
    @Observable
    final class RecentMedia {
        private(set) var access = LibraryAccess.unasked
        /// Nil until the library was read.
        private(set) var items: [RecentItem]?
        private(set) var selection = MediaSelection()
        /// What is marked, with its picture, so the composer shows it at once. Apart from `items`,
        /// because the grid makes way for the mention picker and the marks stay.
        @ObservationIgnored private var marked:
            [RecentItem.ID: (item: RecentItem, picture: ImagePicture?)] = [:]
        /// A grid that fades out can still be here when the next one comes.
        @ObservationIgnored private var followers = 0
        @ObservationIgnored private var window = 0..<0
        @ObservationIgnored private var windowPixels: CGFloat = 0
        @ObservationIgnored private let library = PhotoLibrary()

        /// Asks for access the first time, and reads again after each change until the task ends.
        func follow() async {
            followers += 1
            defer {
                followers -= 1
                if followers == 0 { release() }
            }
            access = PhotoLibrary.access
            if access == .unasked { access = await PhotoLibrary.ask() }
            guard !access.needsSystemPicker, !Task.isCancelled else { return }
            let (changes, change) = AsyncStream<Void>.makeStream(
                bufferingPolicy: .bufferingNewest(1))
            let observer = LibraryObserver { change.yield() }
            PHPhotoLibrary.shared().register(observer)
            defer { PHPhotoLibrary.shared().unregisterChangeObserver(observer) }
            change.yield()
            for await _ in changes {
                let found = await library.recent()
                guard !Task.isCancelled else { break }
                window = 0..<0
                if found != items { items = found }
                selection.keep(Set(found.map(\.id)))
                marked = marked.filter { selection.place(of: $0.key) != nil }
            }
        }

        private func release() {
            items = nil
            window = 0..<0
            Task { [library] in await library.stopCaching() }
        }

        func toggle(_ item: RecentItem, picture: ImagePicture?, room: Int) {
            guard selection.toggle(item.id, room: room) else { return }
            marked[item.id] = selection.place(of: item.id) == nil ? nil : (item, picture)
        }

        func clearSelection() {
            selection.clear()
            marked = [:]
        }

        /// What is marked, in its order. Nothing is marked afterwards.
        func takeSelection() -> [MediaPick] {
            let picks = selection.ids.compactMap { marked[$0] }
                .map { pick($0.item, picture: $0.picture) }
            clearSelection()
            return picks
        }

        private func pick(_ item: RecentItem, picture: ImagePicture?) -> MediaPick {
            let (id, library) = (item.id, library)
            guard let seconds = item.seconds else {
                return .photo(placeholder: picture) { try await library.photo(id) }
            }
            return .video(placeholder: picture, seconds: seconds) { file in
                let movie = try await library.movie(id)
                defer { Captures.remove(movie) }
                return try await VideoReader.convert(movie, into: file)
            }
        }

        func thumbnails(of item: RecentItem, pixels: CGFloat) async -> AsyncStream<UIImage> {
            await library.thumbnails(of: item.id, pixels: pixels)
        }

        func preheat(around index: Int, pixels: CGFloat) {
            let next = MediaWindow.around(index, count: items?.count ?? 0)
            guard next != window || pixels != windowPixels else { return }
            (window, windowPixels) = (next, pixels)
            Task { [library] in await library.preheat(next, pixels: pixels) }
        }

        /// The system's sheet for the photos this app may see.
        func shareMore() {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let scene = scenes.first { $0.activationState == .foregroundActive }
            guard var top = scene?.keyWindow?.rootViewController else { return }
            while let next = top.presentedViewController { top = next }
            PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: top)
        }
    }

    extension ImagePicture {
        /// Decodes before the picture is on the screen, and turns it upright.
        @concurrent
        static func ready(_ image: UIImage) async -> ImagePicture? {
            let upright: UIImage
            if image.imageOrientation == .up {
                upright = image.preparingForDisplay() ?? image
            } else {
                let format = UIGraphicsImageRendererFormat()
                format.scale = image.scale
                upright = UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
                    image.draw(at: .zero)
                }
            }
            return upright.cgImage.map(ImagePicture.init)
        }
    }
#endif
