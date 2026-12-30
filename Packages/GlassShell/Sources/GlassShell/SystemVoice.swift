// SPDX-License-Identifier: AGPL-3.0-only
import GlassCore

#if os(iOS)
    import AVFoundation
#endif

public enum SystemVoice {
    /// Nil where there is no audio session, as in the macOS build of this package.
    @MainActor
    public static func tools() -> VoiceTools? {
        #if os(iOS)
            VoiceTools(recorder: SystemRecorder(), player: SystemPlayer())
        #else
            nil
        #endif
    }
}

#if os(iOS)
    /// Turning the session on and off blocks its thread, so both happen here, in order.
    private enum AudioSession {
        private static let queue = DispatchQueue(label: "audio.session", qos: .userInitiated)

        static func use(
            _ category: AVAudioSession.Category, mode: AVAudioSession.Mode,
            options: AVAudioSession.CategoryOptions
        ) async throws {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    let session = AVAudioSession.sharedInstance()
                    continuation.resume(
                        with: Result {
                            try session.setCategory(category, mode: mode, options: options)
                            try session.setActive(true)
                        })
                }
            }
        }

        /// Music of other apps goes on.
        static func release() {
            queue.async {
                try? AVAudioSession.sharedInstance().setActive(
                    false, options: .notifyOthersOnDeactivation)
            }
        }
    }

    /// Calls back when a phone call begins or the headphones are pulled out.
    @MainActor
    private final class AudioBreaks {
        private var observers: [any NSObjectProtocol] = []

        func watch(_ stop: @escaping @MainActor () -> Void) {
            end()
            let center = NotificationCenter.default
            observers = [
                center.addObserver(
                    forName: AVAudioSession.didBecomeInactiveNotification, object: nil, queue: .main
                ) { note in
                    let context =
                        note.userInfo?[AVAudioSession.deactivationContextKey]
                        as? AVAudioSession.DeactivationContext
                    guard context?.interruptionContext != nil else { return }
                    MainActor.assumeIsolated(stop)
                },
                center.addObserver(
                    forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
                ) { note in
                    let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                    guard
                        reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
                    else { return }
                    MainActor.assumeIsolated(stop)
                },
            ]
        }

        func end() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
        }
    }

    @MainActor
    private final class SystemRecorder: NSObject, VoiceRecorder, AVAudioRecorderDelegate {
        private var recorder: AVAudioRecorder?
        private var ended: (@MainActor () -> Void)?
        private var recorded: Double = 0
        private let breaks = AudioBreaks()

        /// The settings of upstream's apps, which all of them can play.
        private static let settings: [String: any Sendable] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 16_000,
            AVEncoderBitRateKey: 32_000,
            AVEncoderBitRateStrategyKey: AVAudioBitRateStrategy_VariableConstrained,
            AVNumberOfChannelsKey: 1,
        ]

        func start(
            into file: URL, limit: Int, ended: @escaping @MainActor () -> Void
        ) async throws {
            guard await AVAudioApplication.requestRecordPermission() else {
                throw VoiceFailure.microphoneOff
            }
            do {
                try await AudioSession.use(
                    .playAndRecord, mode: .default,
                    options: [.defaultToSpeaker, .allowBluetoothHFP])
                let recorder = try AVAudioRecorder(url: file, settings: Self.settings)
                recorder.delegate = self
                guard recorder.record(forDuration: TimeInterval(limit)) else {
                    throw VoiceFailure.notAvailable
                }
                self.recorder = recorder
            } catch {
                AudioSession.release()
                throw VoiceFailure.notAvailable
            }
            self.ended = ended
            recorded = 0
            breaks.watch { [weak self] in self?.stop() }
        }

        /// The time is zero again once a recorder has stopped.
        private func stop() {
            guard let recorder else { return }
            recorded = max(recorded, recorder.currentTime)
            recorder.stop()
        }

        func finish() -> Double {
            stop()
            close()
            return recorded
        }

        func cancel() {
            recorder?.stop()
            close()
        }

        private func close() {
            guard recorder != nil else { return }
            (recorder, ended) = (nil, nil)
            breaks.end()
            AudioSession.release()
        }

        nonisolated func audioRecorderDidFinishRecording(
            _ recorder: AVAudioRecorder, successfully flag: Bool
        ) {
            let id = ObjectIdentifier(recorder)
            Task { @MainActor in
                guard let current = self.recorder, ObjectIdentifier(current) == id else { return }
                // It ran into the limit when nobody stopped it.
                if recorded == 0 { recorded = Double(VoiceRecording.limit) }
                ended?()
            }
        }
    }

    @MainActor
    private final class SystemPlayer: NSObject, VoicePlayer, AVAudioPlayerDelegate {
        private var player: AVAudioPlayer?
        private var paused: (@MainActor (Bool) -> Void)?
        private let breaks = AudioBreaks()

        var duration: Double { player?.duration ?? 0 }
        var position: Double {
            get { player?.currentTime ?? 0 }
            set { player?.currentTime = newValue }
        }

        func open(_ sound: Data, paused: @escaping @MainActor (Bool) -> Void) throws {
            close()
            let player = try AVAudioPlayer(data: sound)
            player.delegate = self
            player.prepareToPlay()
            self.player = player
            self.paused = paused
        }

        func play() async throws {
            guard let player else { return }
            try await AudioSession.use(.playback, mode: .spokenAudio, options: [])
            guard self.player === player else { return AudioSession.release() }
            breaks.watch { [weak self] in
                self?.pause()
                self?.paused?(false)
            }
            guard player.play() else { throw ChatFailure.unreadableFile }
        }

        func pause() {
            player?.pause()
            breaks.end()
            AudioSession.release()
        }

        func close() {
            guard let player else { return }
            player.stop()
            (self.player, paused) = (nil, nil)
            breaks.end()
            AudioSession.release()
        }

        nonisolated func audioPlayerDidFinishPlaying(
            _ player: AVAudioPlayer, successfully flag: Bool
        ) {
            let id = ObjectIdentifier(player)
            Task { @MainActor in
                guard let current = self.player, ObjectIdentifier(current) == id else { return }
                breaks.end()
                AudioSession.release()
                paused?(true)
            }
        }
    }
#endif
