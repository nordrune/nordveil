// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import AVFoundation
    import AVKit
    import CoreTransferable
    import GlassCore
    import SwiftUI
    import UniformTypeIdentifiers

    /// Folders for videos on their way into the core. A purge and the next launch empty all of them.
    enum Captures {
        /// Moves a video out of the reach of the system's pickers, into a protected folder.
        static func adopt(_ file: URL, isMoving: Bool) throws -> URL {
            let files = FileManager.default
            #if os(iOS)
                let protection: [FileAttributeKey: Any]? = [
                    .protectionKey: FileProtectionType.complete
                ]
            #else
                let protection: [FileAttributeKey: Any]? = nil
            #endif
            let folder = TemporaryExports.captureFolder.appending(path: UUID().uuidString)
            try files.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: protection)
            let target = folder.appending(path: "raw.\(file.pathExtension)")
            if isMoving {
                try files.moveItem(at: file, to: target)
            } else {
                try files.copyItem(at: file, to: target)
            }
            if let protection {
                try files.setAttributes(
                    protection, ofItemAtPath: target.path(percentEncoded: false))
            }
            return target
        }

        static func remove(_ file: URL) {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        }
    }

    /// A video from the photo library, copied while the system still lends it.
    struct PickedMovie: Transferable {
        let file: URL

        static var transferRepresentation: some TransferRepresentation {
            FileRepresentation(importedContentType: .movie) { received in
                PickedMovie(file: try Captures.adopt(received.file, isMoving: false))
            }
        }
    }

    enum VideoReader {
        private static let framePixels = CGSize(width: 1_200, height: 1_200)

        /// Writes an MP4 of upstream's size without the place and the device it was made with, and
        /// deletes the original.
        static func convert(_ raw: URL, into file: URL) async throws -> VideoClip {
            defer { Captures.remove(raw) }
            guard
                let export = AVAssetExportSession(
                    asset: local(raw), presetName: AVAssetExportPreset640x480)
            else { throw ChatFailure.unreadableFile }
            export.metadataItemFilter = .forSharing()
            // The exporter writes only where nothing is. The folder keeps the file protected.
            try FileManager.default.removeItem(at: file)
            try await export.export(to: file, as: .mp4)
            let video = local(file)
            let generator = AVAssetImageGenerator(asset: video)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = framePixels
            let frame = try await generator.image(at: .zero).image
            let seconds = try await video.load(.duration).seconds
            return VideoClip(
                frame: try PhotoReader.encoded(frame, as: .jpeg),
                // A movie can have no known end.
                seconds: seconds.isFinite ? max(0, Int(seconds.rounded())) : 0)
        }

        /// A movie file can point to parts somewhere else, even on a server. Those are never read.
        static func local(_ file: URL) -> AVURLAsset {
            AVURLAsset(
                url: file,
                options: [
                    AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll
                        .rawValue
                ])
        }
    }

    #if os(iOS)
        /// The system's camera for photos and videos.
        struct CameraScreen: View {
            let model: ShellModel
            @State private var isDenied = false

            static var isAvailable: Bool {
                UIImagePickerController.isSourceTypeAvailable(.camera)
            }

            var body: some View {
                Group {
                    if isDenied {
                        NavigationStack {
                            ContentUnavailableView {
                                Label("Camera is off", systemImage: "camera")
                            } actions: {
                                if let settings = URL(string: UIApplication.openSettingsURLString) {
                                    Link("Open Settings", destination: settings)
                                }
                            }
                            .toolbar { SheetCloseButton() }
                        }
                    } else {
                        CameraPicker(finish: take).ignoresSafeArea()
                    }
                }
                .background(.black)
                .task { isDenied = await !AVCaptureDevice.requestAccess(for: .video) }
            }

            private func take(_ capture: CameraPicker.Capture?) {
                model.sheet = nil
                switch capture {
                case .photo(let image):
                    Task { await model.attachPhoto { try await PhotoReader.read(image) } }
                case .video(let raw):
                    Task {
                        await model.attachVideo { try await VideoReader.convert(raw, into: $0) }
                        // It never gets to the conversion when the chat takes no file any more.
                        Captures.remove(raw)
                    }
                case nil: break
                }
            }
        }

        private struct CameraPicker: UIViewControllerRepresentable {
            enum Capture {
                case photo(UIImage)
                case video(URL)
            }

            let finish: @MainActor (Capture?) -> Void

            final class Coordinator: NSObject, UIImagePickerControllerDelegate,
                UINavigationControllerDelegate
            {
                let finish: @MainActor (Capture?) -> Void
                init(finish: @escaping @MainActor (Capture?) -> Void) { self.finish = finish }

                func imagePickerController(
                    _ picker: UIImagePickerController,
                    didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
                ) {
                    if let raw = info[.mediaURL] as? URL {
                        finish((try? Captures.adopt(raw, isMoving: true)).map(Capture.video))
                    } else {
                        finish((info[.originalImage] as? UIImage).map(Capture.photo))
                    }
                }

                func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
                    finish(nil)
                }
            }

            func makeCoordinator() -> Coordinator { Coordinator(finish: finish) }

            func makeUIViewController(context: Context) -> UIImagePickerController {
                let picker = UIImagePickerController()
                picker.sourceType = .camera
                picker.mediaTypes = [UTType.image.identifier, UTType.movie.identifier]
                picker.videoQuality = .typeMedium
                picker.delegate = context.coordinator
                return picker
            }

            func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}
        }

        /// Plays a decrypted copy that lives as long as this screen.
        struct VideoScreen: View {
            let model: ShellModel
            let messageID: Message.ID

            var body: some View {
                NavigationStack {
                    ZStack {
                        Color.black.ignoresSafeArea()
                        if let file = model.content.file {
                            VideoPlayerView(file: file)
                                .ignoresSafeArea(edges: .bottom)
                                .accessibilityIdentifier("video.player")
                        }
                    }
                    .toolbar {
                        SheetCloseButton()
                        if let file = model.content.file {
                            ToolbarItem(placement: .primaryAction) {
                                ShareLink(item: file).accessibilityIdentifier("video.share")
                            }
                        }
                    }
                    .loading("Could not open the video", isReady: model.content.file != nil) {
                        await model.loadFile(messageID)
                    }
                    .privacySensitive()
                }
            }
        }

        private struct VideoPlayerView: UIViewControllerRepresentable {
            let file: URL

            func makeUIViewController(context: Context) -> AVPlayerViewController {
                let controller = AVPlayerViewController()
                controller.player = AVPlayer(
                    playerItem: AVPlayerItem(asset: VideoReader.local(file)))
                // A floating picture would stay on the screen after the chat is covered.
                controller.allowsPictureInPicturePlayback = false
                Task { [weak controller] in
                    // There is no player any more when the screen was closed meanwhile.
                    guard controller?.player != nil else { return }
                    try? await AudioSession.use(.playback, mode: .moviePlayback, options: [])
                    controller?.player?.play()
                }
                return controller
            }

            func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}

            static func dismantleUIViewController(
                _ controller: AVPlayerViewController, coordinator: ()
            ) {
                controller.player?.pause()
                controller.player = nil
                AudioSession.release()
            }
        }
    #endif
#endif
