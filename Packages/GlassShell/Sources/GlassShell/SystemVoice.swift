// SPDX-License-Identifier: AGPL-3.0-only
import GlassCore

#if os(iOS)
    import AVFoundation
    import AudioToolbox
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
                let session = AVAudioSession.sharedInstance()
                try? session.setActive(false, options: .notifyOthersOnDeactivation)
                try? session.setAllowHapticsAndSystemSoundsDuringRecording(false)
            }
        }

        /// The system keeps the phone still while the microphone is on, until the next `release`.
        static func allowHaptics() {
            queue.async {
                try? AVAudioSession.sharedInstance()
                    .setAllowHapticsAndSystemSoundsDuringRecording(true)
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
        /// Seconds before the limit when the user is warned, which needs haptics.
        private static let notice = 31.0
        /// Seconds before the limit when the next file is made.
        private static let lead = 5.0
        /// Seconds that both files have, so no word is lost between them.
        private static let overlap = 0.3

        private var recorder: AVAudioRecorder?
        /// Waits for its time, or records already, while `recorder` comes to its limit.
        private var following: AVAudioRecorder?
        private var lookout: Task<Void, Never>?
        private var limit = 0
        /// Changes with every order, so a start that waited knows that it is outdated.
        private var order = 0
        /// A start has asked for the session and has no recorder yet.
        private var isStarting = false
        private var events: RecorderEvents?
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

        func start(into file: URL, limit: Int, events: RecorderEvents) async throws {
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
            (self.limit, self.events) = (limit, events)
            (started, recorded) = (.now, nil)
            breaks.watch { [weak self] in self?.stop() }
            lookAhead()
        }

        private func lookAhead() {
            lookout?.cancel()
            lookout = Task { [weak self, limit] in
                try? await Task.sleep(for: .seconds(Double(limit) - Self.notice))
                guard !Task.isCancelled else { return }
                AudioSession.allowHaptics()
                try? await Task.sleep(for: .seconds(Self.notice - Self.lead))
                guard !Task.isCancelled else { return }
                await self?.prepareNext()
            }
        }

        /// Without a next recorder this one ends at its limit, and says so.
        private func prepareNext() async {
            guard let current = recorder, let file = await events?.nextFile(),
                recorder === current, recorded == nil, current.isRecording,
                let next = try? AVAudioRecorder(url: file, settings: Self.settings)
            else { return }
            next.delegate = self
            next.prepareToRecord()
            let wait = max(0, Double(limit) - current.currentTime - Self.overlap)
            guard
                next.record(
                    atTime: next.deviceCurrentTime + wait, forDuration: TimeInterval(limit))
            else { return }
            following = next
        }

        /// False when there is nothing to go on with.
        private func moveOn() -> Bool {
            guard recorded == nil, elapsed >= Double(limit) - 1, let next = following,
                next.isRecording || next.record(forDuration: TimeInterval(limit))
            else { return false }
            let seconds = elapsed
            (recorder, following) = (next, nil)
            started = .now - .seconds(Self.overlap)
            lookAhead()
            events?.movedOn(seconds)
            return true
        }

        private func stop() {
            guard let recorder, recorded == nil else { return }
            recorded = recorder.currentTime > 0 ? recorder.currentTime : elapsed
            recorder.stop()
        }

        /// A recorder that has stopped by itself says zero.
        private var elapsed: Double {
            min((ContinuousClock.now - started) / .seconds(1), Double(limit))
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
            lookout?.cancel()
            following?.stop()
            (recorder, following, lookout) = (nil, nil, nil)
            (events, isStarting) = (nil, false)
            breaks.end()
            AudioSession.release()
        }

        nonisolated func audioRecorderDidFinishRecording(
            _ recorder: AVAudioRecorder, successfully flag: Bool
        ) {
            let id = ObjectIdentifier(recorder)
            Task { @MainActor in
                guard let current = self.recorder, ObjectIdentifier(current) == id else { return }
                if flag, moveOn() { return }
                // A length of zero is thrown away, like a slip of the finger.
                recorded = flag ? recorded ?? elapsed : 0
                events?.ended()
            }
        }
    }

    /// What the decoder reads from, instead of a file.
    private final class SoundBytes {
        let data: Data

        init(_ data: Data) { self.data = data }
    }

    /// Decodes a sound from memory, one piece at a time. A small file can hold hours, and all of
    /// its samples together would fill the memory.
    private final class SoundReader {
        /// Fixed, so the engine never gets a rate that a sender made up.
        private static let sampleRate = 48_000.0
        /// One second.
        private static let pieceLength: AVAudioFrameCount = 48_000
        /// Seconds. A sender can make up a length that no whole number holds.
        private static let limit = 1e9

        let format: AVAudioFormat
        let duration: Double
        /// The decoder has only a pointer to it.
        private let bytes: SoundBytes
        private let audio: AudioFileID
        private let file: ExtAudioFileRef
        private let fileRate: Double
        private let fileLength: Int64

        init(_ sound: Data) throws {
            let bytes = SoundBytes(sound)
            // Closing the file may still read, also when this throws.
            defer { withExtendedLifetime(bytes) {} }
            var opened: AudioFileID?
            let status = AudioFileOpenWithCallbacks(
                Unmanaged.passUnretained(bytes).toOpaque(),
                { client, position, count, buffer, actual in
                    let data = Unmanaged<SoundBytes>.fromOpaque(client).takeUnretainedValue().data
                    actual.pointee = 0
                    guard position >= 0, position <= Int64(data.count) else {
                        return kAudioFilePositionError
                    }
                    let start = Int(position)
                    let length = min(Int(count), data.count - start)
                    data.withUnsafeBytes {
                        guard let base = $0.baseAddress, length > 0 else { return }
                        buffer.copyMemory(from: base + start, byteCount: length)
                    }
                    actual.pointee = UInt32(length)
                    return noErr
                },
                nil,
                { client in
                    let bytes = Unmanaged<SoundBytes>.fromOpaque(client).takeUnretainedValue()
                    return Int64(bytes.data.count)
                },
                nil, 0, &opened)
            guard status == noErr, let audio = opened else { throw ChatFailure.unreadableFile }
            var wrapped: ExtAudioFileRef?
            guard ExtAudioFileWrapAudioFileID(audio, false, &wrapped) == noErr, let file = wrapped
            else {
                AudioFileClose(audio)
                throw ChatFailure.unreadableFile
            }
            var source = AudioStreamBasicDescription()
            var sourceSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            var length: Int64 = 0
            var lengthSize = UInt32(MemoryLayout<Int64>.size)
            guard
                ExtAudioFileGetProperty(
                    file, kExtAudioFileProperty_FileDataFormat, &sourceSize, &source) == noErr,
                ExtAudioFileGetProperty(
                    file, kExtAudioFileProperty_FileLengthFrames, &lengthSize, &length) == noErr,
                source.mSampleRate.isFinite, source.mSampleRate > 0,
                source.mChannelsPerFrame > 0, length > 0,
                Double(length) / source.mSampleRate < Self.limit,
                let format = AVAudioFormat(
                    standardFormatWithSampleRate: Self.sampleRate,
                    channels: min(source.mChannelsPerFrame, 2)),
                ExtAudioFileSetProperty(
                    file, kExtAudioFileProperty_ClientDataFormat, sourceSize,
                    format.streamDescription) == noErr
            else {
                ExtAudioFileDispose(file)
                AudioFileClose(audio)
                throw ChatFailure.unreadableFile
            }
            self.bytes = bytes
            self.audio = audio
            self.file = file
            self.format = format
            fileRate = source.mSampleRate
            fileLength = length
            duration = Double(length) / source.mSampleRate
        }

        deinit {
            ExtAudioFileDispose(file)
            AudioFileClose(audio)
        }

        func seek(to seconds: Double) throws {
            // Counted in the frames of the file, not in the ones that come out.
            let frame = min(fileLength - 1, max(0, Int64(min(seconds, duration) * fileRate)))
            guard ExtAudioFileSeek(file, frame) == noErr else { throw ChatFailure.unreadableFile }
        }

        /// Nil at the end.
        func next() throws -> AVAudioPCMBuffer? {
            guard
                let piece = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: Self.pieceLength)
            else { throw ChatFailure.unreadableFile }
            // The decoder writes at most as much as the buffer says it has.
            piece.frameLength = Self.pieceLength
            var count = Self.pieceLength
            guard ExtAudioFileRead(file, &count, piece.mutableAudioBufferList) == noErr else {
                throw ChatFailure.unreadableFile
            }
            piece.frameLength = count
            return count > 0 ? piece : nil
        }
    }

    /// `AVAudioPlayer` ends at double speed, so an engine stretches the time. It is built for each
    /// start and thrown away at each stop, because one that stopped keeps the formats of the old
    /// route.
    @MainActor
    private final class SystemPlayer: VoicePlayer {
        private struct Chain {
            let engine = AVAudioEngine()
            let node = AVAudioPlayerNode()
            let pitch = AVAudioUnitTimePitch()
        }

        /// Pieces that wait in the node. At the highest speed they last more than a second.
        private static let queueLength = 4

        private var sound: SoundReader?
        /// Nil while it is paused.
        private var chain: Chain?
        /// Where the chain plays.
        private var outputs: Set<AVAudioSession.Port> = []
        private var changes: (any NSObjectProtocol)?
        private var paused: (@MainActor (Bool) -> Void)?
        /// Changes with every order, so one that waited for the speaker knows that it is outdated.
        private var order = 0
        /// Changes when the node starts over, so the pieces from before are not counted.
        private var run = 0
        private var queued = 0
        /// Seconds in the sound where the node started.
        private var start = 0.0
        /// The last known position, for when the engine cannot tell.
        private var reached = 0.0
        /// Our turn with the audio session, while we have it.
        private var turn: Int?
        private let breaks = AudioBreaks()

        var rate = 1.0 {
            didSet { chain?.pitch.rate = Float(rate) }
        }

        var duration: Double { sound?.duration ?? 0 }

        var position: Double {
            get {
                if let node = chain?.node, let rendered = node.lastRenderTime,
                    let played = node.playerTime(forNodeTime: rendered), played.isSampleTimeValid
                {
                    // It counts seconds of the sound, whatever the speed is.
                    let seconds = Double(played.sampleTime) / played.sampleRate
                    reached = min(duration, start + max(0, seconds))
                }
                return reached
            }
            set {
                reached = min(duration, max(0, newValue))
                guard chain != nil else { return }
                do { try cue() } catch { fail() }
            }
        }

        func open(_ sound: Data, paused: @escaping @MainActor (Bool) -> Void) throws {
            close()
            self.sound = try SoundReader(sound)
            self.paused = paused
        }

        func play() async throws {
            guard let sound else { return }
            order += 1
            let order = order
            let turn = try await AudioSession.use(.playback, mode: .spokenAudio, options: [])
            // Whoever came in between uses the session now, or nobody does.
            guard order == self.order, self.sound === sound else {
                return AudioSession.release(turn)
            }
            self.turn = turn
            breaks.watch { [weak self] in self?.fail() }
            do {
                try begin(on: Self.currentOutputs)
            } catch {
                pause()
                throw ChatFailure.unreadableFile
            }
        }

        func pause() {
            order += 1
            halt()
            breaks.end()
            AudioSession.release(turn)
            turn = nil
        }

        func close() {
            pause()
            (sound, paused, reached) = (nil, nil, 0)
        }

        /// Pauses without being asked.
        private func fail() {
            pause()
            paused?(false)
        }

        private static var currentOutputs: Set<AVAudioSession.Port> {
            Set(AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType))
        }

        private func begin(on outputs: Set<AVAudioSession.Port>) throws {
            halt()
            guard let sound else { return }
            self.outputs = outputs
            let chain = Chain()
            chain.pitch.rate = Float(rate)
            chain.engine.attach(chain.node)
            chain.engine.attach(chain.pitch)
            chain.engine.connect(chain.node, to: chain.pitch, format: sound.format)
            chain.engine.connect(
                chain.pitch, to: chain.engine.mainMixerNode, format: sound.format)
            self.chain = chain
            try chain.engine.start()
            // Headphones with another sample rate stop the engine. It waits for this callback, so
            // tearing it down in there would never end.
            let id = ObjectIdentifier(chain.engine)
            changes = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: chain.engine, queue: nil
            ) { [weak self] _ in
                Task { @MainActor [weak self] in self?.restart(id) }
            }
            try cue()
        }

        private func restart(_ id: ObjectIdentifier) {
            guard let chain, ObjectIdentifier(chain.engine) == id else { return }
            // This can come before the break, and would go on out loud without the headphones.
            let current = Self.currentOutputs
            guard outputs.subtracting(current).isSubset(of: [.builtInSpeaker, .builtInReceiver])
            else { return fail() }
            do { try begin(on: current) } catch { fail() }
        }

        private func halt() {
            guard let chain else { return }
            _ = position
            run += 1
            if let changes { NotificationCenter.default.removeObserver(changes) }
            changes = nil
            chain.node.stop()
            chain.engine.stop()
            self.chain = nil
        }

        /// Plays on from `reached`.
        private func cue() throws {
            guard let chain, let sound else { return }
            run += 1
            chain.node.stop()
            // It still holds a tail of what played before.
            chain.pitch.reset()
            (queued, start) = (0, reached)
            if start < sound.duration { try sound.seek(to: start) }
            try fill()
            if queued == 0 {
                // Asked to play from the very end.
                let run = run
                Task { didPlay(0, in: run) }
            } else if chain.engine.isRunning {
                chain.node.play()
            }
        }

        /// Nothing at the very end, where some files refuse to seek.
        private func fill() throws {
            guard let chain, let sound, start < sound.duration else { return }
            let run = run
            while queued < Self.queueLength, let piece = try sound.next() {
                queued += 1
                // Called on a thread of the engine, so it must not belong to the main actor.
                chain.node.scheduleBuffer(piece, completionCallbackType: .dataPlayedBack) {
                    @Sendable [weak self] _ in
                    Task { @MainActor [weak self] in self?.didPlay(1, in: run) }
                }
            }
        }

        /// Pieces are over. An engine that stopped by itself reports all of them at once, and then
        /// `restart` or a break follows.
        private func didPlay(_ pieces: Int, in run: Int) {
            guard run == self.run, let chain, chain.engine.isRunning else { return }
            queued -= pieces
            _ = position
            // What is left of a damaged file is skipped.
            try? fill()
            guard queued == 0 else { return }
            pause()
            reached = duration
            paused?(true)
        }
    }
#endif
