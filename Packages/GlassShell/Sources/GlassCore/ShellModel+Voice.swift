// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

// Voice messages: the recording in the composer, and the one player.

extension ShellModel {
    /// Keeps the screen on, because leaving the app would end what is going on.
    public var keepsScreenOn: Bool {
        isImporting || isFilming || recording != nil || moveOut.isActive || moveIn.isActive
            || calls?.active?.showsVideo == true
    }

    // MARK: Recording

    public func startRecording() async {
        guard let voice, let chat = selected, chat.canSend, chat.canSendVoice, recording == nil,
            attachments.isEmpty, calls?.isInCall != true
        else { return }
        stopPlayback()
        recording = .starting
        let generation = attachmentGeneration
        let succeeded = await perform("Could not record") {
            let file = try await self.backend.reserveCapture(name: "voice.m4a")
            do {
                try self.requireAttachment(generation)
                try await voice.recorder.start(
                    into: file, limit: VoiceRecording.limit, events: self.recorderEvents)
                guard generation == self.attachmentGeneration else {
                    // The recorder belongs to a newer recording if there is one.
                    if self.recording == nil { voice.recorder.cancel() }
                    throw CancellationError()
                }
            } catch {
                await self.backend.removeCapture(file)
                throw error
            }
            self.capture = file
            self.recording = .active(since: .now)
        }
        if !succeeded, generation == attachmentGeneration { recording = nil }
    }

    private var recorderEvents: RecorderEvents {
        RecorderEvents(
            nextFile: { [weak self] in await self?.reserveNextPart() },
            movedOn: { [weak self] in self?.beginNextPart(after: $0) },
            ended: { [weak self] in self?.recordingDidEnd() })
    }

    /// Counts from one.
    public var recordingPart: Int { voiceParts.count + 1 }

    private func reserveNextPart() async -> URL? {
        guard let current = capture, recordingPart < VoiceRecording.maximumParts,
            let file = try? await backend.reserveCapture(name: "voice.m4a")
        else { return nil }
        // The recording may be over by now, or another one may have begun.
        guard capture == current, nextCapture == nil else {
            await backend.removeCapture(file)
            return nil
        }
        nextCapture = file
        return file
    }

    /// Nothing is sent here. The full part waits until the user sends or discards all of them.
    private func beginNextPart(after seconds: Double) {
        guard let file = capture, let next = nextCapture, case .active = recording else { return }
        (capture, nextCapture) = (next, nil)
        recording = .active(since: .now)
        guard let job = voiceJob((file, seconds)) else {
            Task { [backend] in await backend.removeCapture(file) }
            return
        }
        voiceParts.append(VoicePart(seconds: Self.shown(seconds), job: job))
        Task { await follow(part: job) }
    }

    private func follow(part job: StagingJob) async {
        await perform("Could not keep a part of the recording") {
            let result = await job.result()
            // The composer gave it up, it became the attachment, or a submitted message has it.
            guard let index = self.voiceParts.firstIndex(where: { $0.job === job }) else {
                await job.disposed()
                throw CancellationError()
            }
            do {
                self.voiceParts[index].file = try result.get()
                self.voiceParts[index].job = nil
            } catch {
                self.voiceParts.remove(at: index)
                job.dispose(in: self.backend)
                await job.disposed()
                throw error
            }
        }
    }

    /// Makes the last part the attachment when there is none. Returns its job if it is not ready,
    /// which the caller has to follow or to send.
    func takeUpLastPart() -> StagingJob? {
        guard attachments.isEmpty, let last = voiceParts.popLast() else { return nil }
        if let job = last.job {
            attachments = [newItem(.preparing(job))]
        } else if let file = last.file {
            attachments = [newItem(.ready(file))]
        }
        return last.job
    }

    func dropVoiceParts() {
        let parts = voiceParts
        guard !parts.isEmpty else { return }
        voiceParts = []
        for part in parts {
            part.job?.dispose(in: backend)
            guard let file = part.file else { continue }
            if isCurrent(file.source) { stopPlayback() }
            Task { [backend] in await backend.discard(file) }
        }
    }

    /// Encrypts the recording and keeps it in the composer, where it can be played before it is
    /// sent.
    public func finishRecording() async {
        if let sound = stopRecorder() { await keep(sound) }
    }

    private func recordingDidEnd() {
        guard let sound = stopRecorder() else { return }
        keepInBackground(sound, didEndAtLimit: sound.seconds >= Double(VoiceRecording.limit - 1))
    }

    func keepInBackground(_ sound: (file: URL, seconds: Double), didEndAtLimit: Bool = false) {
        let (job, discardedFile) = startKeeping(sound, didEndAtLimit: didEndAtLimit)
        Task {
            if let discardedFile { await backend.removeCapture(discardedFile) }
            if let job { await follow(job) }
        }
    }

    func keep(_ sound: (file: URL, seconds: Double), didEndAtLimit: Bool = false) async {
        let (job, discardedFile) = startKeeping(sound, didEndAtLimit: didEndAtLimit)
        if let discardedFile { await backend.removeCapture(discardedFile) }
        if let job { await follow(job) }
    }

    private func startKeeping(
        _ sound: (file: URL, seconds: Double), didEndAtLimit: Bool
    ) -> (job: StagingJob?, discardedFile: URL?) {
        if didEndAtLimit {
            alert = ShellAlert(
                title: "The recording has ended",
                message: "It cannot get any longer. All of it waits in the chat until you send it.")
        }
        guard let job = voiceJob(sound) else {
            return (takeUpLastPart(), sound.file)
        }
        attachmentGeneration += 1
        editTarget = nil
        attachments = [newItem(.preparing(job))]
        return (job, nil)
    }

    /// Nil when nothing is being recorded yet.
    func stopRecorder() -> (file: URL, seconds: Double)? {
        guard let voice, let file = capture, case .active = recording else { return nil }
        let seconds = voice.recorder.finish()
        (recording, capture) = (nil, nil)
        dropNextCapture()
        return (file, seconds)
    }

    private func dropNextCapture() {
        guard let file = nextCapture else { return }
        nextCapture = nil
        Task { [backend] in await backend.removeCapture(file) }
    }

    /// Whole seconds, as other apps show them.
    private static func shown(_ seconds: Double) -> Int { max(1, Int(seconds.rounded())) }

    /// Nil when it is not worth a message, or the chat takes none any more.
    func voiceJob(_ sound: (file: URL, seconds: Double)) -> StagingJob? {
        guard sound.seconds >= VoiceRecording.minimum, selected?.canSend == true, !isStaging
        else { return nil }
        let seconds = Self.shown(sound.seconds)
        return StagingJob(
            .voice(seconds: seconds), canRepeat: false,
            cleanUp: { [backend] in await backend.removeCapture(sound.file) },
            work: { _ in try await self.backend.stageVoice(at: sound.file, seconds: seconds) })
    }

    /// Also deletes the parts that are over.
    public func cancelRecording() {
        guard recording != nil else { return }
        attachmentGeneration += 1
        recording = nil
        voice?.recorder.cancel()
        dropVoiceParts()
        dropNextCapture()
        // One that is still starting deletes its own file.
        guard let file = capture else { return }
        capture = nil
        Task { [backend] in await backend.removeCapture(file) }
    }

    func requireAttachment(_ generation: Int) throws {
        guard generation == attachmentGeneration else { throw CancellationError() }
    }

    // MARK: Playback

    public func isCurrent(_ source: FileSource) -> Bool { playback?.name == source.filePath }

    /// Seconds. The player moves on without telling, so views ask again while it plays.
    public func position(of source: FileSource) -> Double {
        isCurrent(source) ? voice?.player.position ?? 0 : 0
    }

    /// Plays, pauses, or goes on. Starting one voice message stops the one before.
    public func togglePlayback(of source: FileSource) async {
        guard let voice, recording == nil, calls?.isInCall != true else { return }
        pendingVoicePlay = nil
        if isCurrent(source) {
            if playback?.isPlaying == true {
                voice.player.pause()
                playback?.isPlaying = false
            } else {
                await play()
            }
            return
        }
        stopPlayback()
        let generation = playbackGeneration
        let succeeded = await perform("Could not play this") {
            let sound = try await self.current { try await self.backend.contents(of: source) }
            guard generation == self.playbackGeneration else { throw CancellationError() }
            do {
                try voice.player.open(sound) { [weak self] in
                    self?.didPause(source, isAtEnd: $0)
                }
            } catch {
                throw ChatFailure.unreadableFile
            }
            voice.player.rate = self.voiceSpeed.rawValue
            self.playback = VoicePlayback(
                name: source.filePath, isPlaying: false, duration: voice.player.duration)
        }
        if succeeded { await play() }
    }

    /// Plays the message that was tapped before it was here, or forgets it when it will not come.
    func playIfPending(_ update: Message, in chat: Conversation.ID) {
        guard pendingVoicePlay == update.id, chat == selection else { return }
        let message = message(update.id) ?? update
        guard !message.isDeleted, let file = message.file else { return pendingVoicePlay = nil }
        switch file.transfer {
        case .waiting, .moving: return
        case .offered where !file.isOfferedAgain: return
        case .offered, .done, .cancelled, .failed: pendingVoicePlay = nil
        }
        // Nothing starts to sound behind a cover or another screen.
        guard file.transfer == .done, message.isPlayable, let source = file.source,
            gate.showsContent, sheet == nil, recording == nil
        else { return }
        let generation = playbackGeneration
        Task {
            guard generation == playbackGeneration else { return }
            await togglePlayback(of: source)
        }
    }

    /// Also while it plays.
    public func cycleVoiceSpeed() {
        voiceSpeed = voiceSpeed.next
        voice?.player.rate = voiceSpeed.rawValue
    }

    private func play() async {
        let generation = playbackGeneration
        playback?.isPlaying = true
        let succeeded = await perform("Could not play this") { try await self.voice?.player.play() }
        if !succeeded, generation == playbackGeneration { stopPlayback() }
    }

    private func didPause(_ source: FileSource, isAtEnd: Bool) {
        guard isCurrent(source) else { return }
        if isAtEnd { voice?.player.position = 0 }
        playback?.isPlaying = false
    }

    public func seek(_ source: FileSource, to seconds: Double) {
        guard isCurrent(source), let voice, let playback else { return }
        voice.player.position = min(playback.duration, max(0, seconds))
    }

    /// Forgets the decrypted sound, and the message that waits to play.
    public func stopPlayback() {
        pendingVoicePlay = nil
        playbackGeneration += 1
        guard playback != nil else { return }
        playback = nil
        voice?.player.close()
    }
}
