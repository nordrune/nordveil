// SPDX-License-Identifier: AGPL-3.0-only
#if os(iOS)
    @preconcurrency import AVFoundation
    import GlassCore
    import Observation
    import UIKit

    /// Collects one photo. `didFinishCaptureFor` always comes last.
    private final class PhotoReceiver: NSObject, AVCapturePhotoCaptureDelegate,
        // @unchecked Sendable: AVFoundation calls the methods one after another on its own queue.
        @unchecked Sendable
    {
        private let onExposed: @Sendable () -> Void
        private let onEnd: @Sendable (Result<Data, any Error>) -> Void
        private var data: Data?

        init(
            onExposed: @escaping @Sendable () -> Void,
            onEnd: @escaping @Sendable (Result<Data, any Error>) -> Void
        ) {
            self.onExposed = onExposed
            self.onEnd = onEnd
        }

        func photoOutput(
            _ output: AVCapturePhotoOutput,
            didCapturePhotoFor resolvedSettings: AVCaptureResolvedPhotoSettings
        ) {
            onExposed()
        }

        func photoOutput(
            _ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto,
            error: (any Error)?
        ) {
            data = error == nil ? photo.fileDataRepresentation() : nil
        }

        func photoOutput(
            _ output: AVCapturePhotoOutput,
            didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
            error: (any Error)?
        ) {
            onEnd(data.map { .success($0) } ?? .failure(error ?? CameraFailure.photo))
        }
    }

    private final class MovieReceiver: NSObject, AVCaptureFileOutputRecordingDelegate, Sendable {
        private let onStart: @Sendable () -> Void
        /// False when the file cannot be used.
        private let onEnd: @Sendable (Bool) -> Void

        init(onStart: @escaping @Sendable () -> Void, onEnd: @escaping @Sendable (Bool) -> Void) {
            self.onStart = onStart
            self.onEnd = onEnd
        }

        func fileOutput(
            _ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL,
            from connections: [AVCaptureConnection]
        ) {
            onStart()
        }

        /// The limit and a phone call end it with an error too, and the file is whole all the same.
        func fileOutput(
            _ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
            from connections: [AVCaptureConnection], error: (any Error)?
        ) {
            let details = (error as NSError?)?.userInfo
            onEnd(
                error == nil
                    || details?[AVErrorRecordingSuccessfullyFinishedKey] as? Bool == true)
        }
    }

    /// Owns the capture session. Its calls block, so they run on their own queue.
    private actor CaptureService {
        struct Source: Sendable {
            let device: AVCaptureDevice
            let lens: CameraLens
        }

        nonisolated let session = AVCaptureSession()
        private let queue = DispatchSerialQueue(label: "camera.session")
        private let photos = AVCapturePhotoOutput()
        private let movies = AVCaptureMovieFileOutput()
        private var input: AVCaptureDeviceInput?
        private var microphone: AVCaptureDeviceInput?
        /// The outputs do not keep their delegates.
        private var photoReceivers: [Int64: PhotoReceiver] = [:]
        private var movieReceiver: MovieReceiver?

        nonisolated var unownedExecutor: UnownedSerialExecutor {
            queue.asUnownedSerialExecutor()
        }

        /// The back camera that switches between all its lenses, or the front camera. On iPhone Duo
        /// the front one is virtual and follows the fold between the inner and the outer camera.
        static func device(front: Bool) -> AVCaptureDevice? {
            let types: [AVCaptureDevice.DeviceType] =
                front
                ? [.builtInWideAngleCamera, .builtInUltraWideCamera]
                : [
                    .builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera,
                    .builtInWideAngleCamera,
                ]
            return AVCaptureDevice.DiscoverySession(
                deviceTypes: types, mediaType: .video, position: front ? .front : .back
            ).devices.first
        }

        func start() throws -> Source {
            let hasBack = Self.device(front: false) != nil
            let source = try use(front: !hasBack, mode: .photo, hasSound: false)
            session.startRunning()
            return source
        }

        /// False when it does not run again.
        func resume() -> Bool {
            if input != nil, !session.isRunning { session.startRunning() }
            return session.isRunning
        }

        /// Also ends a recording.
        func stop() {
            shine(.off)
            if session.isRunning { session.stopRunning() }
        }

        func use(front: Bool, mode: CameraMode, hasSound: Bool) throws -> Source {
            guard let device = Self.device(front: front) else { throw CameraFailure.missing }
            try connect(AVCaptureDeviceInput(device: device), mode: mode, hasSound: hasSound)
            let lens = CameraLens(
                isFront: front, canFlip: Self.device(front: !front) != nil,
                hasFlash: device.hasFlash, hasTorch: device.hasTorch,
                factors: device
                    .minAvailableVideoZoomFactor...device
                    .maxAvailableVideoZoomFactor,
                multiplier: device.displayVideoZoomFactorMultiplier)
            // A new format resets the zoom, so this comes after the connection.
            zoom(to: lens.zoom(1))
            return Source(device: device, lens: lens)
        }

        private func connect(
            _ next: AVCaptureDeviceInput, mode: CameraMode, hasSound: Bool
        ) throws {
            shine(.off)
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            // Music of other apps plays on for a photo. `CaptureModel` sets the audio up for a video.
            session.automaticallyConfiguresApplicationAudioSession = false
            // Every camera has these two, so the old preset never keeps the next camera out.
            session.sessionPreset = mode == .photo ? .photo : .high
            let old = input
            if let old { session.removeInput(old) }
            guard session.canAddInput(next) else {
                if let old, session.canAddInput(old) { session.addInput(old) }
                throw CameraFailure.missing
            }
            session.addInput(next)
            input = next
            // A photo output beside a movie output loses its fast capture.
            switch mode {
            case .photo:
                if let microphone { session.removeInput(microphone) }
                microphone = nil
                try replace(movies, with: photos)
                photos.maxPhotoQualityPrioritization = .balanced
                if photos.isResponsiveCaptureSupported { photos.isResponsiveCaptureEnabled = true }
                if photos.isCameraSensorOrientationCompensationSupported {
                    // The rotation coordinator levels photos, so rotating them twice costs time.
                    photos.isCameraSensorOrientationCompensationEnabled = false
                }
            case .video:
                try replace(photos, with: movies)
                movies.maxRecordedDuration = CMTime(
                    value: CMTimeValue(VideoRecording.limit), timescale: 1)
                // The video is sent in at most 720p, so more only makes the conversion slower.
                if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
                if hasSound, microphone == nil, let device = AVCaptureDevice.default(for: .audio),
                    let sound = try? AVCaptureDeviceInput(device: device),
                    session.canAddInput(sound)
                {
                    session.addInput(sound)
                    microphone = sound
                }
            }
        }

        private func replace(_ old: AVCaptureOutput, with next: AVCaptureOutput) throws {
            if session.outputs.contains(old) { session.removeOutput(old) }
            guard !session.outputs.contains(next) else { return }
            guard session.canAddOutput(next) else { throw CameraFailure.missing }
            session.addOutput(next)
        }

        private func adjust(_ change: (AVCaptureDevice) -> Void) {
            guard let device = input?.device, (try? device.lockForConfiguration()) != nil else {
                return
            }
            change(device)
            device.unlockForConfiguration()
        }

        /// As shown, so 1 is the main lens.
        func zoom(to zoom: Double) {
            adjust { device in
                let factor = zoom / device.displayVideoZoomFactorMultiplier
                device.videoZoomFactor = min(
                    max(factor, device.minAvailableVideoZoomFactor),
                    device.maxAvailableVideoZoomFactor)
            }
        }

        /// In the coordinates of the sensor, from 0 to 1.
        func focus(at point: CGPoint) {
            adjust { device in
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = point
                    if device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    }
                }
                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = point
                    if device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                    }
                }
            }
        }

        private func level(_ connection: AVCaptureConnection, _ angle: CGFloat) {
            if connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
        }

        /// The angle becomes the Exif orientation, which `ImageStripper` turns into upright pixels.
        /// `onExposed` says that the phone may move again.
        func capture(
            flash: CameraFlash, angle: CGFloat, onExposed: @escaping @Sendable () -> Void
        ) async throws -> Data {
            guard session.isRunning, let connection = photos.connection(with: .video),
                connection.isActive
            else { throw CameraFailure.photo }
            level(connection, angle)
            guard photos.availablePhotoCodecTypes.contains(.jpeg) else { throw CameraFailure.photo }
            let settings = AVCapturePhotoSettings(
                format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
            let mode: AVCaptureDevice.FlashMode =
                switch flash {
                case .auto: .auto
                case .on: .on
                case .off: .off
                }
            if photos.supportedFlashModes.contains(mode) { settings.flashMode = mode }
            settings.photoQualityPrioritization = .balanced
            let id = settings.uniqueID
            defer { photoReceivers[id] = nil }
            return try await withCheckedThrowingContinuation { continuation in
                let receiver = PhotoReceiver(onExposed: onExposed) {
                    continuation.resume(with: $0)
                }
                photoReceivers[id] = receiver
                photos.capturePhoto(with: settings, delegate: receiver)
            }
        }

        /// Nothing may be at `file` yet. `onEnd` follows whenever this does not throw, and only once
        /// the torch is off, so it never darkens the next recording.
        func record(
            to file: URL, light: CameraFlash, angle: CGFloat,
            onStart: @escaping @Sendable () -> Void, onEnd: @escaping @Sendable (Bool) -> Void
        ) throws {
            guard session.isRunning, !movies.isRecording,
                let connection = movies.connection(with: .video), connection.isActive
            else { throw CameraFailure.video }
            level(connection, angle)
            let torch: AVCaptureDevice.TorchMode =
                switch light {
                case .auto: .auto
                case .on: .on
                case .off: .off
                }
            shine(torch)
            let receiver = MovieReceiver(onStart: onStart) { [weak self] isWhole in
                Task { [weak self] in
                    await self?.didFinishRecording()
                    onEnd(isWhole)
                }
            }
            movieReceiver = receiver
            movies.startRecording(to: file, recordingDelegate: receiver)
        }

        func endRecording() {
            movies.stopRecording()
            shine(.off)
        }

        /// However it ended: the limit, a phone call, an error, or `endRecording`.
        private func didFinishRecording() {
            shine(.off)
        }

        private func shine(_ mode: AVCaptureDevice.TorchMode) {
            adjust { device in
                if device.hasTorch, device.isTorchModeSupported(mode) { device.torchMode = mode }
            }
        }
    }

    final class CameraPreviewView: UIView {
        override static var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

        var videoLayer: AVCaptureVideoPreviewLayer? { layer as? AVCaptureVideoPreviewLayer }
    }

    /// One use of the camera, from opening it until it is closed.
    @MainActor
    @Observable
    final class CaptureModel {
        enum Phase: Equatable {
            case starting
            case ready
            /// The user or a restriction turned the camera off for this app.
            case denied
            case unavailable(String)
        }

        enum Recording: Equatable {
            case starting
            case active(since: Date)
            /// The last frames are being written.
            case ending
        }

        struct Focus: Equatable, Identifiable {
            let id: Int
            let point: CGPoint
        }

        static let isAvailable =
            CaptureService.device(front: false) != nil || CaptureService.device(front: true) != nil

        private(set) var phase = Phase.starting
        private(set) var mode = CameraMode.photo
        private(set) var lens: CameraLens?
        private(set) var zoom = 1.0
        var flash = CameraFlash.auto
        private(set) var focus: Focus?
        private(set) var isCapturing = false
        /// Another lens or mode is being set up.
        private(set) var isChanging = false
        private(set) var recording: Recording?
        /// Another app or a call uses the camera.
        var isInterrupted = false
        private(set) var notice: String?
        @ObservationIgnored let preview = CameraPreviewView()
        @ObservationIgnored private let service = CaptureService()
        @ObservationIgnored private var rotation: AVCaptureDevice.RotationCoordinator?
        @ObservationIgnored private var rotationObserver: NSKeyValueObservation?
        /// Taken, and still being developed.
        @ObservationIgnored private var photos: Set<Task<Data, any Error>> = []
        @ObservationIgnored private var onVideo: (@MainActor (URL) -> Void)?
        /// Our turn with the audio session, while we have it.
        @ObservationIgnored private var soundTurn: Int?
        @ObservationIgnored private var isClosed = false
        /// The one that has the camera. A view that goes away with a transition closes its camera only
        /// after the next one has opened, so whoever opens closes the one before.
        private static weak var current: CaptureModel?
        /// Ends when every camera that was closed has let go of the hardware.
        private static var teardown: Task<Void, Never>?

        var session: AVCaptureSession { service.session }

        var isFilming: Bool { if case .active = recording { true } else { false } }

        /// Takes a photo or records right now.
        var isShutterOn: Bool { isCapturing || recording != nil }

        /// Whether a photo or a recording can begin.
        var isIdle: Bool {
            phase == .ready && !isCapturing && !isChanging && !isInterrupted && recording == nil
        }

        // MARK: Opening and closing

        func start() async {
            guard phase == .starting, !isClosed else { return }
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                phase = .denied
                return
            }
            guard !isClosed else { return }
            if Self.current !== self { Self.current?.stop() }
            Self.current = self
            await Self.teardown?.value
            guard !isClosed else { return }
            preview.videoLayer?.videoGravity = .resizeAspectFill
            preview.videoLayer?.session = service.session
            do {
                let source = try await service.start()
                guard !isClosed else { return }
                show(source)
                phase = .ready
            } catch {
                phase = .unavailable(ShellModel.describe(error))
            }
        }

        /// A photo that is still being developed finishes first. A recording is thrown away.
        func stop() {
            guard !isClosed else { return }
            isClosed = true
            rotationObserver = nil
            onVideo = nil
            Self.teardown = Task { [photos, service, earlier = Self.teardown] in
                for photo in photos { _ = await photo.result }
                await service.stop()
                releaseSound()
                await earlier?.value
            }
        }

        func recover() async {
            guard phase == .ready, !isClosed else { return }
            if await !service.resume() { notice = ShellModel.describe(CameraFailure.stopped) }
        }

        private func show(_ source: CaptureService.Source) {
            lens = source.lens
            zoom = source.lens.zoom(1)
            focus = nil
            let rotation = AVCaptureDevice.RotationCoordinator(
                device: source.device, previewLayer: preview.videoLayer)
            self.rotation = rotation
            // The coordinator reports changes on the main queue.
            rotationObserver = rotation.observe(
                \.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]
            ) { [weak self] rotation, _ in
                let angle = rotation.videoRotationAngleForHorizonLevelPreview
                MainActor.assumeIsolated { self?.levelPreview(angle) }
            }
        }

        private func levelPreview(_ angle: CGFloat) {
            guard let connection = preview.videoLayer?.connection,
                connection.isVideoRotationAngleSupported(angle)
            else { return }
            connection.videoRotationAngle = angle
        }

        // MARK: Controls

        func flip() async {
            guard isIdle, let lens, lens.canFlip else { return }
            await change(front: !lens.isFront, mode: mode)
        }

        func use(_ next: CameraMode) async {
            guard isIdle, let lens, next != mode else { return }
            await change(front: lens.isFront, mode: next)
        }

        private func change(front: Bool, mode next: CameraMode) async {
            isChanging = true
            defer { isChanging = false }
            notice = nil
            if next == .video, soundTurn == nil { await openMicrophone() }
            // Another lens or mode would take the output away from a photo that is being developed.
            for photo in photos { _ = await photo.result }
            guard !isClosed else { return releaseSound() }
            do {
                let source = try await service.use(
                    front: front, mode: next, hasSound: soundTurn != nil)
                guard !isClosed else { return releaseSound() }
                show(source)
                mode = next
            } catch {
                notice = ShellModel.describe(error)
            }
            if mode == .photo || isClosed { releaseSound() }
        }

        /// A video without sound is better than none. The caller releases the sound when the camera
        /// has closed by now.
        private func openMicrophone() async {
            if await AVAudioApplication.requestRecordPermission(), !isClosed,
                let turn = try? await AudioSession.use(
                    .playAndRecord, mode: .videoRecording, options: .defaultToSpeaker)
            {
                soundTurn = turn
            } else if !isClosed {
                notice = "The microphone is off, so the video has no sound."
            }
        }

        /// Leaves the audio alone when a voice message has it by now.
        private func releaseSound() {
            AudioSession.release(soundTurn)
            soundTurn = nil
        }

        func setZoom(_ value: Double) {
            guard phase == .ready, let lens else { return }
            let next = lens.zoom(value)
            guard next != zoom else { return }
            zoom = next
            Task { await service.zoom(to: next) }
        }

        /// In the coordinates of `preview`.
        func focus(at point: CGPoint) {
            guard phase == .ready, let layer = preview.videoLayer else { return }
            focus = Focus(id: (focus?.id ?? 0) + 1, point: point)
            let target = layer.captureDevicePointConverted(fromLayerPoint: point)
            Task { await service.focus(at: target) }
        }

        // MARK: Capturing

        /// What the shutter does now.
        func press(
            onPhoto: @MainActor (@escaping @Sendable () async throws -> Data) -> Void,
            onVideo: @escaping @MainActor (URL) -> Void
        ) async {
            switch mode {
            case .photo: await shoot(onPhoto)
            case .video where isFilming: await endRecording()
            case .video: await record(onVideo)
            }
        }

        /// Hands the photo over as soon as it is exposed, so the camera can close while the photo is
        /// still being developed.
        func shoot(
            _ onPhoto: @MainActor (@escaping @Sendable () async throws -> Data) -> Void
        ) async {
            guard isIdle, mode == .photo else { return }
            isCapturing = true
            defer { isCapturing = false }
            notice = nil
            let (exposures, exposure) = AsyncStream<Void>.makeStream()
            let angle = rotation?.videoRotationAngleForHorizonLevelCapture ?? 0
            let photo = Task { [service, flash] in
                defer { exposure.finish() }
                return try await service.capture(flash: flash, angle: angle) { exposure.yield() }
            }
            photos.insert(photo)
            Task {
                _ = await photo.result
                photos.remove(photo)
            }
            var isExposed = false
            for await _ in exposures {
                isExposed = true
                break
            }
            guard !isClosed else { return }
            if isExposed {
                onPhoto { try await photo.value }
            } else {
                notice = ShellModel.describe(CameraFailure.photo)
            }
        }

        /// `onVideo` owns the file it gets.
        func record(_ onVideo: @escaping @MainActor (URL) -> Void) async {
            guard isIdle, mode == .video else { return }
            recording = .starting
            notice = nil
            self.onVideo = onVideo
            let angle = rotation?.videoRotationAngleForHorizonLevelCapture ?? 0
            var file: URL?
            do {
                let raw = try Captures.reserve(kind: "mov")
                file = raw
                try await service.record(to: raw, light: flash, angle: angle) { [weak self] in
                    Captures.protect(raw)
                    Task { @MainActor [weak self] in self?.didStart() }
                } onEnd: { [weak self] isWhole in
                    Task { @MainActor [weak self] in
                        guard let self else { return Captures.remove(raw) }
                        self.didEnd(raw, isWhole: isWhole)
                    }
                }
            } catch {
                if let file { Captures.remove(file) }
                (recording, self.onVideo) = (nil, nil)
                notice = ShellModel.describe(error)
            }
        }

        func endRecording() async {
            guard case .active = recording else { return }
            recording = .ending
            await service.endRecording()
        }

        private func didStart() {
            if recording == .starting { recording = .active(since: .now) }
        }

        private func didEnd(_ file: URL, isWhole: Bool) {
            let onVideo = onVideo
            (recording, self.onVideo) = (nil, nil)
            guard !isClosed, isWhole, let onVideo else {
                Captures.remove(file)
                if !isClosed { notice = ShellModel.describe(CameraFailure.video) }
                return
            }
            onVideo(file)
        }
    }
#endif
