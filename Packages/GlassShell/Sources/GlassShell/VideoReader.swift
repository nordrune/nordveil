// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(SwiftUI)
    import AVFoundation
    import CoreMedia
    import GlassCore

    enum VideoReader {
        private static let framePixels = CGSize(width: 1_200, height: 1_200)

        /// Writes a small MP4 without the place and the device it was made with.
        static func convert(_ raw: URL, into file: URL) async throws -> VideoClip {
            // The writer writes only where nothing is. The folder keeps the file protected.
            try FileManager.default.removeItem(at: file)
            try await encode(local(raw), into: file)
            let video = local(file)
            let generator = AVAssetImageGenerator(asset: video)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = framePixels
            let frame = try await generator.image(at: .zero).image
            let seconds = try await video.load(.duration).seconds
            return VideoClip(
                // Only this device sees it. The core makes the small picture of the message from it.
                frame: try PhotoReader.encoded(frame, as: .jpeg, quality: 0.9),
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

        // MARK: Encoding

        /// One picture track or sound track on its way from the reader to the writer.
        // @unchecked Sendable: each one is used by a single task, and nobody keeps the ends.
        private struct Lane: @unchecked Sendable {
            let samples:
                AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>
            let target: AVAssetWriterInput.SampleBufferReceiver

            func run() async throws {
                // Also after a failure, because the writer makes the other lane wait for this one.
                defer { target.finish() }
                while let sample = try await samples.next() {
                    try Task.checkCancellation()
                    try await target.append(sample)
                }
            }
        }

        /// The pictures are drawn again upright and in the colors of plain HD, which also turns HDR
        /// into what every screen shows. Nothing but pixels and sound reaches the new file, so no
        /// metadata does.
        private static func encode(_ asset: AVURLAsset, into file: URL) async throws {
            guard let video = try await asset.loadTracks(withMediaType: .video).first else {
                throw ChatFailure.unreadableFile
            }
            let sound = try await soundTrack(of: asset)
            let (size, turn, shown) = try await video.load(
                .naturalSize, .preferredTransform, .timeRange)
            let (frameRate, bitRate) = try await video.load(.nominalFrameRate, .estimatedDataRate)
            let duration = try await asset.load(.duration)
            let box = CGRect(origin: .zero, size: size).applying(turn)
            let plan = try VideoPlan(
                VideoSource(
                    width: box.width, height: box.height, frameRate: Double(frameRate),
                    bitRate: Double(bitRate), seconds: duration.seconds, sound: sound?.source))

            let upright =
                turn
                .concatenating(CGAffineTransform(translationX: -box.minX, y: -box.minY))
                .concatenating(
                    CGAffineTransform(
                        scaleX: CGFloat(plan.width) / box.width,
                        y: CGFloat(plan.height) / box.height))
            let pictures = AVAssetReaderVideoCompositionOutput(
                videoTracks: [video],
                videoSettings: [
                    kCVPixelBufferPixelFormatTypeKey as String:
                        kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                ])
            pictures.videoComposition = composition(of: video, upright, plan, duration)

            let reader = try AVAssetReader(asset: asset)
            let range = span(of: shown, in: duration)
            reader.timeRange = range
            let writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
            writer.shouldOptimizeForNetworkUse = true
            var lanes = [
                try lane(from: pictures, reader, to: .video, videoSettings(plan), writer)
            ]
            if let sound, let form = plan.sound {
                let samples = AVAssetReaderAudioMixOutput(
                    audioTracks: [sound.track], audioSettings: rawSoundSettings(form))
                lanes.append(
                    try lane(from: samples, reader, to: .audio, soundSettings(form), writer))
            }

            try reader.start()
            try writer.start()
            writer.startSession(atSourceTime: range.start)
            do {
                try await withThrowingTaskGroup(of: Void.self) { group in
                    for lane in lanes { group.addTask { try await lane.run() } }
                    try await group.waitForAll()
                }
                try Task.checkCancellation()
            } catch {
                reader.cancelReading()
                writer.cancelWriting()
                throw error
            }
            writer.endSession(atSourceTime: range.end)
            await writer.finishWriting()
            guard writer.status == .completed else {
                throw writer.error ?? ChatFailure.unreadableFile
            }
        }

        /// Newer iPhones add a second track with spatial sound that only they can read.
        private static func soundTrack(
            of asset: AVURLAsset
        ) async throws -> (track: AVAssetTrack, source: VideoSource.Sound)? {
            for track in try await asset.loadTracks(withMediaType: .audio) {
                let (isEnabled, formats) = try await track.load(.isEnabled, .formatDescriptions)
                guard isEnabled, let format = formats.first?.audioStreamBasicDescription else {
                    continue
                }
                return (
                    track,
                    VideoSource.Sound(
                        channels: Int(format.mChannelsPerFrame), sampleRate: format.mSampleRate)
                )
            }
            return nil
        }

        /// The microphone and the camera start and stop a moment apart. The picture decides, so a
        /// video never begins or ends in black.
        private static func span(of shown: CMTimeRange, in duration: CMTime) -> CMTimeRange {
            guard duration.isValid, duration > .zero else {
                return CMTimeRange(start: .zero, duration: .zero)
            }
            guard shown.isValid, !shown.isEmpty else {
                return CMTimeRange(start: .zero, duration: duration)
            }
            let moment = CMTime(value: 1, timescale: 2)
            let start = shown.start > .zero && shown.start < moment ? shown.start : .zero
            let end = shown.end < duration && duration - shown.end < moment ? shown.end : duration
            guard start < end else { return CMTimeRange(start: .zero, duration: duration) }
            return CMTimeRange(start: start, end: end)
        }

        private static func composition(
            of video: AVAssetTrack, _ upright: CGAffineTransform,
            _ plan: VideoPlan, _ duration: CMTime
        ) -> AVVideoComposition {
            var layer = AVVideoCompositionLayerInstruction.Configuration(assetTrack: video)
            layer.setTransform(upright, at: .zero)
            let whole = AVVideoCompositionInstruction.Configuration(
                layerInstructions: [AVVideoCompositionLayerInstruction(configuration: layer)],
                timeRange: CMTimeRange(start: .zero, duration: duration))
            let scene = AVVideoComposition.Configuration(
                colorPrimaries: AVVideoColorPrimaries_ITU_R_709_2,
                colorTransferFunction: AVVideoTransferFunction_ITU_R_709_2,
                colorYCbCrMatrix: AVVideoYCbCrMatrix_ITU_R_709_2,
                frameDuration: CMTime(value: 1, timescale: CMTimeScale(plan.frameRate)),
                instructions: [AVVideoCompositionInstruction(configuration: whole)],
                renderSize: CGSize(width: plan.width, height: plan.height),
                sourceTrackIDForFrameTiming: kCMPersistentTrackID_Invalid)
            return AVVideoComposition(configuration: scene)
        }

        /// Asks first, because the system ends the app over an end that does not fit.
        private static func lane(
            from output: AVAssetReaderOutput, _ reader: AVAssetReader, to type: AVMediaType,
            _ settings: [String: Any], _ writer: AVAssetWriter
        ) throws -> Lane {
            guard reader.canAdd(output),
                writer.canApply(outputSettings: settings, forMediaType: type)
            else { throw ChatFailure.unreadableFile }
            let input = AVAssetWriterInput(mediaType: type, outputSettings: settings)
            guard writer.canAdd(input) else { throw ChatFailure.unreadableFile }
            return Lane(
                samples: reader.outputProvider(for: output),
                target: writer.inputReceiver(for: input))
        }

        private static func videoSettings(_ plan: VideoPlan) -> [String: Any] {
            [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: plan.width,
                AVVideoHeightKey: plan.height,
                AVVideoColorPropertiesKey: [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
                ],
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: plan.bitRate,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                    AVVideoH264EntropyModeKey: AVVideoH264EntropyModeCABAC,
                    AVVideoExpectedSourceFrameRateKey: plan.frameRate,
                    AVVideoMaxKeyFrameIntervalDurationKey: 3,
                ] as [String: Any],
            ]
        }

        private static func rawSoundSettings(_ sound: VideoPlan.Sound) -> [String: Any] {
            [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVNumberOfChannelsKey: sound.channels,
                AVSampleRateKey: sound.sampleRate,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ]
        }

        private static func soundSettings(_ sound: VideoPlan.Sound) -> [String: Any] {
            [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: sound.channels,
                AVSampleRateKey: sound.sampleRate,
                AVEncoderBitRateKey: sound.bitRate,
            ]
        }
    }
#endif
