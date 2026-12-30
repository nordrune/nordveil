// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import AVFoundation
    import AVKit
    import Combine
    import CoreTransferable
    import GlassCore
    import SwiftUI
    import UniformTypeIdentifiers

    /// Folders for videos and pasted files on their way into the core. A purge empties all that no
    /// submitted message needs, and the next launch the rest.
    enum Captures {
        #if os(iOS)
            private static let protection: [FileAttributeKey: any Sendable]? = [
                .protectionKey: FileProtectionType.complete
            ]
        #else
            private static let protection: [FileAttributeKey: any Sendable]? = nil
        #endif

        /// A place in a protected folder of its own, with nothing there yet.
        static func reserve(kind: String) throws -> URL { try reserve(name: "raw.\(kind)") }

        private static func reserve(name: String) throws -> URL {
            let folder = TemporaryExports.captureFolder.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: protection)
            return folder.appending(path: name)
        }

        /// A protected copy of a file the system only lends.
        static func keep(_ lent: URL, name: String) throws -> URL {
            try fill(name) { try FileManager.default.copyItem(at: lent, to: $0) }
        }

        static func write(_ data: Data, name: String) throws -> URL {
            try fill(name) { try data.write(to: $0, options: .completeFileProtection) }
        }

        private static func fill(_ name: String, _ write: (URL) throws -> Void) throws -> URL {
            let file = try reserve(name: FileName.safe(name))
            do {
                try write(file)
            } catch {
                remove(file)
                throw error
            }
            protect(file)
            return file
        }

        static func protect(_ file: URL) {
            guard let protection else { return }
            try? FileManager.default.setAttributes(
                protection, ofItemAtPath: file.path(percentEncoded: false))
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
                try PickedMovie(
                    file: Captures.keep(
                        received.file, name: "raw.\(received.file.pathExtension)"))
            }
        }
    }

    enum VideoReader {
        private static let framePixels = CGSize(width: 1_200, height: 1_200)

        /// Writes an MP4 of upstream's size without the place and the device it was made with.
        static func convert(_ raw: URL, into file: URL) async throws -> VideoClip {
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
        /// Takes one photo or video and closes at once. It waits in the composer, where it can be
        /// removed, so there is nothing to confirm here.
        struct CameraScreen: View {
            @Environment(\.layoutMetrics) private var metrics
            let model: ShellModel
            @State private var camera = CaptureModel()

            static var isAvailable: Bool { CaptureModel.isAvailable }

            var body: some View {
                ZStack {
                    Color.black.ignoresSafeArea()
                    switch camera.phase {
                    // On screen from the start, because the preview is only leveled inside a window.
                    case .starting, .ready:
                        CameraStage(camera: camera).ignoresSafeArea()
                        if camera.phase == .starting { ProgressView() }
                    case .denied:
                        ContentUnavailableView {
                            Label("Camera is off", systemImage: "camera")
                        } actions: {
                            if let settings = URL(string: UIApplication.openSettingsURLString) {
                                Link("Open Settings", destination: settings)
                            }
                        }
                    case .unavailable(let reason):
                        ContentUnavailableView(
                            "The camera did not start", systemImage: "camera",
                            description: Text(reason))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: isWide ? .trailing : .bottom) {
                    if camera.phase == .ready { controls }
                }
                // Alone on the leading side. A Live Activity can cover the other corner.
                .overlay(alignment: .topLeading) {
                    CameraButton(title: "Cancel", symbol: "xmark") { model.sheet = nil }
                        .accessibilityIdentifier("camera.cancel")
                        .padding(.horizontal, metrics.gutter)
                        .padding(.vertical, Space.sm)
                }
                .task { await camera.start() }
                .onDisappear {
                    camera.stop()
                    model.isFilming = false
                }
                .onChange(of: camera.recording != nil) { _, isOn in model.isFilming = isOn }
                .onReceive(notes(AVCaptureSession.wasInterruptedNotification)) { _ in
                    camera.isInterrupted = true
                }
                .onReceive(notes(AVCaptureSession.interruptionEndedNotification)) { _ in
                    camera.isInterrupted = false
                }
                .onReceive(notes(AVCaptureSession.runtimeErrorNotification)) { _ in
                    Task { await camera.recover() }
                }
            }

            private func notes(_ name: Notification.Name) -> some Publisher<Notification, Never> {
                NotificationCenter.default.publisher(for: name, object: camera.session)
                    .receive(on: DispatchQueue.main)
            }

            private var isWide: Bool {
                metrics.posture == .compactLandscape || metrics.posture == .split
            }

            /// Below the picture in portrait, and beside it under the thumb in landscape.
            private var controls: some View {
                let bar =
                    isWide
                    ? AnyLayout(VStackLayout(spacing: Space.md))
                    : AnyLayout(HStackLayout(spacing: Space.xl))
                return VStack(spacing: Space.md) {
                    if let notice { note(notice) }
                    if case .active(let since) = camera.recording { elapsed(since) }
                    ZoomButton(camera: camera)
                    bar {
                        light
                        shutter
                        CameraButton(
                            title: "Switch camera", symbol: "arrow.triangle.2.circlepath.camera"
                        ) {
                            Task { await camera.flip() }
                        }
                        .disabled(!camera.isIdle || camera.lens?.canFlip != true)
                        .accessibilityIdentifier("camera.flip")
                    }
                    modes
                }
                .padding(isWide ? .horizontal : .bottom, Space.lg)
            }

            private var notice: String? {
                camera.isInterrupted ? "Another app is using the camera." : camera.notice
            }

            private func note(_ text: String) -> some View {
                Text(text)
                    .font(.footnote.weight(.medium))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Space.md)
                    .padding(.vertical, Space.sm)
                    .background(
                        .black.opacity(CameraSize.scrim), in: .rect(cornerRadius: Radius.card)
                    )
                    .frame(maxWidth: isWide ? PhotoSize.bubbleWidth : metrics.readableWidth)
                    .accessibilityIdentifier("camera.notice")
            }

            private func elapsed(_ since: Date) -> some View {
                let limit = TimeInterval(VideoRecording.limit)
                return Label {
                    Text(
                        timerInterval: since...since.addingTimeInterval(limit),
                        countsDown: false)
                } icon: {
                    Image(systemName: "record.circle").foregroundStyle(.red)
                }
                .font(.footnote.monospacedDigit().weight(.medium))
                .padding(.horizontal, Space.md)
                .padding(.vertical, Space.sm)
                .background(.black.opacity(CameraSize.scrim), in: .capsule)
                .accessibilityIdentifier("camera.elapsed")
            }

            private var light: some View {
                CameraButton(title: "Flash", symbol: camera.flash.symbol) {
                    camera.flash = camera.flash.next
                }
                .disabled(!camera.isIdle || camera.lens?.hasLight(for: camera.mode) != true)
                .accessibilityValue(camera.flash.label)
                .accessibilityIdentifier("camera.flash")
            }

            private var shutter: some View {
                ShutterButton(mode: camera.mode, isOn: isShutterOn, action: press)
                    .disabled(!camera.isIdle && !isFilming)
            }

            private var isFilming: Bool {
                if case .active = camera.recording { true } else { false }
            }

            private var isShutterOn: Bool { camera.isCapturing || camera.recording != nil }

            private var modes: some View {
                GlassEffectContainer(spacing: Space.xs) {
                    HStack(spacing: Space.xs) {
                        ForEach(CameraMode.allCases, id: \.self) { mode in
                            Button {
                                Task { await camera.use(mode) }
                            } label: {
                                Text(mode.label)
                                    .font(.footnote.weight(.semibold))
                                    .padding(.horizontal, Space.md)
                                    .frame(minHeight: Space.touch)
                                    .background(.black.opacity(CameraSize.scrim), in: .capsule)
                                    .shellGlassPill(isSelected: camera.mode == mode)
                                    .contentShape(.capsule)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(camera.mode == mode ? .isSelected : [])
                            .accessibilityIdentifier("camera.mode.\(mode)")
                        }
                    }
                }
                .disabled(!camera.isIdle)
            }

            private func press() {
                Task {
                    switch camera.mode {
                    case .photo: await camera.shoot(attachPhoto)
                    case .video where isFilming: await camera.endRecording()
                    case .video: await camera.record(attachVideo)
                    }
                }
            }

            private func attachPhoto(_ photo: @escaping @Sendable () async throws -> Data) {
                model.sheet = nil
                Task { await model.attachPhoto(photo) }
            }

            private func attachVideo(_ video: URL) {
                model.sheet = nil
                Task {
                    await model.attachVideo {
                        try await VideoReader.convert(video, into: $0)
                    } cleanUp: {
                        Captures.remove(video)
                    }
                }
            }
        }

        /// The live picture with pinch to zoom and tap to focus.
        private struct CameraStage: View {
            let camera: CaptureModel
            @State private var pinchStart: Double?

            var body: some View {
                CameraPreview(view: camera.preview)
                    .opacity(camera.isChanging || camera.isInterrupted ? 0.3 : 1)
                    .animation(.easeOut(duration: 0.2), value: camera.isChanging)
                    .contentShape(.rect)
                    .gesture(
                        MagnifyGesture()
                            .onChanged { pinch in
                                let start = pinchStart ?? camera.zoom
                                pinchStart = start
                                camera.setZoom(start * pinch.magnification)
                            }
                            .onEnded { _ in pinchStart = nil }
                    )
                    .simultaneousGesture(
                        SpatialTapGesture().onEnded { camera.focus(at: $0.location) }
                    )
                    .overlay {
                        if let focus = camera.focus {
                            FocusMark().position(focus.point).id(focus.id)
                        }
                    }
                    .accessibilityElement()
                    .accessibilityLabel("Camera picture")
                    .accessibilityIdentifier("camera.preview")
            }
        }

        private struct CameraPreview: UIViewRepresentable {
            let view: CameraPreviewView

            func makeUIView(context: Context) -> CameraPreviewView { view }

            func updateUIView(_ view: CameraPreviewView, context: Context) {}
        }

        /// Settles where the user tapped, then goes away.
        private struct FocusMark: View {
            @Environment(\.accessibilityReduceMotion) private var reducesMotion
            @State private var isSettled = false
            @State private var isOver = false

            var body: some View {
                RoundedRectangle(cornerRadius: Radius.field, style: .continuous)
                    .strokeBorder(.yellow, lineWidth: Space.xxs)
                    .frame(width: CameraSize.focus, height: CameraSize.focus)
                    .scaleEffect(isSettled || reducesMotion ? 1 : 1.35)
                    .opacity(isOver ? 0 : 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .task {
                        withAnimation(.snappy(duration: 0.25)) { isSettled = true }
                        try? await Task.sleep(for: .seconds(1.2))
                        withAnimation(.easeOut(duration: 0.3)) { isOver = true }
                    }
            }
        }

        /// Reads the zoom alone, so a pinch never redraws the other controls. A tap goes back to the
        /// main lens.
        private struct ZoomButton: View {
            let camera: CaptureModel

            var body: some View {
                Button {
                    camera.setZoom(1)
                } label: {
                    Text(CameraLens.label(camera.zoom))
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .padding(.horizontal, Space.md)
                        .frame(minWidth: Space.touch, minHeight: Space.touch)
                        .background(.black.opacity(CameraSize.scrim), in: .capsule)
                        .shellGlassSurface(in: .capsule, interactive: true)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Zoom")
                .accessibilityValue(CameraLens.label(camera.zoom))
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: camera.setZoom(camera.zoom + 1)
                    case .decrement: camera.setZoom(camera.zoom - 1)
                    @unknown default: break
                    }
                }
                .accessibilityIdentifier("camera.zoom")
            }
        }

        private struct CameraButton: View {
            @Environment(\.isEnabled) private var isEnabled
            let title: String
            let symbol: String
            let action: () -> Void

            var body: some View {
                Button(action: action) {
                    Label(title, systemImage: symbol)
                        .labelStyle(.iconOnly)
                        .font(.headline)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: Space.touch, height: Space.touch)
                        .background(.black.opacity(CameraSize.scrim), in: .circle)
                        .shellGlassSurface(in: .circle, interactive: true)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .opacity(isEnabled ? 1 : 0.45)
            }
        }

        private struct ShutterButton: View {
            let mode: CameraMode
            /// Takes a photo or records right now.
            let isOn: Bool
            let action: () -> Void

            var body: some View {
                Button(action: action) {
                    Circle()
                        .strokeBorder(.white, lineWidth: Space.xs)
                        .background(.black.opacity(CameraSize.scrim), in: .circle)
                        .frame(width: CameraSize.shutter, height: CameraSize.shutter)
                }
                .buttonStyle(ShutterStyle(mode: mode, isOn: isOn))
                .sensoryFeedback(.impact(weight: .medium), trigger: isOn) { _, isOn in isOn }
                .accessibilityLabel(
                    mode == .photo ? "Take photo" : isOn ? "Stop recording" : "Record video"
                )
                .accessibilityIdentifier("camera.shutter")
            }
        }

        private struct ShutterStyle: ButtonStyle {
            let mode: CameraMode
            let isOn: Bool

            func makeBody(configuration: Configuration) -> some View {
                let isStop = mode == .video && isOn
                return configuration.label
                    .overlay {
                        RoundedRectangle(
                            cornerRadius: isStop ? Radius.field : CameraSize.shutter / 2,
                            style: .continuous
                        )
                        .fill(mode == .photo ? Color.white : .red)
                        .padding(isStop ? Space.xl : Space.sm)
                        .scaleEffect(configuration.isPressed || (isOn && !isStop) ? 0.86 : 1)
                        .animation(.snappy(duration: 0.15), value: configuration.isPressed)
                        .animation(.snappy(duration: 0.2), value: isStop)
                    }
                    .contentShape(.circle)
            }
        }

        /// Plays a decrypted copy that lives as long as this screen.
        struct VideoScreen: View {
            let model: ShellModel
            var isDraft = false
            let load: () async -> Void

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
                        if isDraft { DraftRemoveButton(model: model) }
                        if !isDraft, let file = model.content.file {
                            ToolbarItem(placement: .primaryAction) {
                                ShareLink(item: file).accessibilityIdentifier("video.share")
                            }
                        }
                    }
                    .loading("Could not open the video", isReady: model.content.file != nil) {
                        await load()
                    }
                    .privacySensitive()
                }
            }
        }

        private struct VideoPlayerView: UIViewControllerRepresentable {
            let file: URL

            @MainActor
            final class Coordinator {
                /// Our turn with the audio session, while we have it.
                var turn: Int?
            }

            func makeCoordinator() -> Coordinator { Coordinator() }

            func makeUIViewController(context: Context) -> AVPlayerViewController {
                let controller = AVPlayerViewController()
                controller.player = AVPlayer(
                    playerItem: AVPlayerItem(asset: VideoReader.local(file)))
                // A floating picture would stay on the screen after the chat is covered.
                controller.allowsPictureInPicturePlayback = false
                Task { [weak controller, coordinator = context.coordinator] in
                    // There is no player any more when the screen was closed meanwhile.
                    guard controller?.player != nil else { return }
                    let turn = try? await AudioSession.use(
                        .playback, mode: .moviePlayback, options: [])
                    guard let player = controller?.player else {
                        return AudioSession.release(turn)
                    }
                    coordinator.turn = turn
                    player.play()
                }
                return controller
            }

            func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}

            static func dismantleUIViewController(
                _ controller: AVPlayerViewController, coordinator: Coordinator
            ) {
                controller.player?.pause()
                controller.player = nil
                AudioSession.release(coordinator.turn)
            }
        }
    #endif
#endif
