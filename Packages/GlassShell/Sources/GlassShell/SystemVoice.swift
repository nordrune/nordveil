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
    enum AudioSession {
        private static let queue = DispatchQueue(label: "audio.session", qos: .userInitiated)
        /// Changes with every `use`. Whoever releases late checks that nobody came after.
        @MainActor private static var turn = 0

        /// On the main actor like its callers, so it takes its place in the queue when it is called
        /// and a later `release` stays behind it. Returns the turn it took, because `turn` may have
        /// moved on by then.
        @MainActor
        @discardableResult
        static func use(
            _ category: AVAudioSession.Category, mode: AVAudioSession.Mode,
            options: AVAudioSession.CategoryOptions
        ) async throws -> Int {
            turn += 1
            let claimed = turn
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
            return claimed
        }

        /// Leaves the audio alone when someone else has it by now. Nil had no turn.
        @MainActor
        static func release(_ turn: Int?) {
            if let turn, turn == self.turn { release() }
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
        /// Changes with every order, so a start that waited knows that it is outdated.
        private var order = 0
        /// A start has asked for the session and has no recorder yet.
        private var isStarting = false
        private var ended: (@MainActor () -> Void)?
        private var started = ContinuousClock.now
        /// Seconds. Nil while it records.
        private var recorded: Double?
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
            cancel()
            let order = order
            let isAllowed = await AVAudioApplication.requestRecordPermission()
            guard order == self.order else { throw CancellationError() }
            guard isAllowed else { throw VoiceFailure.microphoneOff }
            isStarting = true
            do {
                try await AudioSession.use(
                    .playAndRecord, mode: .default,
                    options: [.defaultToSpeaker, .allowBluetoothHFP])
                // Whoever came in between has released the session, or uses it now.
                guard order == self.order else { throw CancellationError() }
                let recorder = try AVAudioRecorder(url: file, settings: Self.settings)
                recorder.delegate = self
                guard recorder.record(forDuration: TimeInterval(limit)) else {
                    throw VoiceFailure.notAvailable
                }
                self.recorder = recorder
                isStarting = false
            } catch {
                guard order == self.order else { throw CancellationError() }
                close()
                throw VoiceFailure.notAvailable
            }
            self.ended = ended
            (started, recorded) = (.now, nil)
            breaks.watch { [weak self] in self?.stop() }
        }

        private func stop() {
            guard let recorder, recorded == nil else { return }
            recorded = recorder.currentTime > 0 ? recorder.currentTime : elapsed
            recorder.stop()
        }

        /// A recorder that has stopped by itself says zero.
        private var elapsed: Double {
            min((ContinuousClock.now - started) / .seconds(1), Double(VoiceRecording.limit))
        }

        func finish() -> Double {
            order += 1
            stop()
            close()
            return recorded ?? 0
        }

        func cancel() {
            order += 1
            recorder?.stop()
            close()
        }

        private func close() {
            guard recorder != nil || isStarting else { return }
            (recorder, ended, isStarting) = (nil, nil, false)
            breaks.end()
            AudioSession.release()
        }

        nonisolated func audioRecorderDidFinishRecording(
            _ recorder: AVAudioRecorder, successfully flag: Bool
        ) {
            let id = ObjectIdentifier(recorder)
            Task { @MainActor in
                guard let current = self.recorder, ObjectIdentifier(current) == id else { return }
                // A length of zero is thrown away, like a slip of the finger.
                recorded = flag ? recorded ?? elapsed : 0
                ended?()
            }
        }
    }

    @MainActor
    private final class SystemPlayer: NSObject, VoicePlayer, AVAudioPlayerDelegate {
        private var player: AVAudioPlayer?
        private var paused: (@MainActor (Bool) -> Void)?
        /// Changes with every order, so one that waited for the speaker knows that it is outdated.
        private var order = 0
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
            order += 1
            let order = order
            try await AudioSession.use(.playback, mode: .spokenAudio, options: [])
            // Whoever came in between has released the session, or uses it now.
            guard order == self.order, self.player === player else { return }
            breaks.watch { [weak self] in
                self?.pause()
                self?.paused?(false)
            }
            guard player.play() else { throw ChatFailure.unreadableFile }
        }

        func pause() {
            order += 1
            player?.pause()
            breaks.end()
            AudioSession.release()
        }

        func close() {
            order += 1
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
