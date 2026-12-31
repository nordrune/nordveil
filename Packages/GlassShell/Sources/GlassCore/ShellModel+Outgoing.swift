// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

// Messages between the composer and the core. They belong to no screen: closing the chat, a purge,
// and an app switch leave them alone.

extension ShellModel: OutgoingQueue {
    /// What waits in the open chat, in the order it goes out.
    public var shownOutgoing: [OutgoingMessage] {
        guard let selection, search?.text.isEmpty != false else { return [] }
        return outgoing.filter { $0.chat == selection }
    }

    // MARK: Submitting

    /// Takes what the composer holds and empties it, also while an attachment is still being
    /// prepared. Nil when there is nothing to send.
    @discardableResult
    public func submit(_ text: String) -> OutgoingMessage.ID? {
        let text = privacy.outgoing(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let chat = selected, chat.canSend, editTarget == nil else { return nil }
        if recording != nil {
            guard let sound = stopRecorder() else { return nil }
            if let job = voiceJob(sound) {
                attachments = [newItem(.preparing(job))]
            } else {
                Task { [backend] in await backend.removeCapture(sound.file) }
                guard !voiceParts.isEmpty else { return nil }
                _ = takeUpLastPart()
            }
        }
        guard !text.isEmpty || !attachments.isEmpty else { return nil }
        let quote =
            replyTarget.map {
                Message.Quote(
                    messageID: $0.id, sender: $0.isOutgoing ? "You" : $0.sender ?? chat.name,
                    text: $0.plainText ?? $0.summary)
            } ?? awaitedReply.map { Message.Quote(messageID: $0, sender: nil, text: "") }
        let mentions = Mentions.used(draftMentions[chat.id] ?? [:], in: text)
        typealias Piece = (
            id: StagedItem.ID?, file: StagedFile?, job: StagingJob?, picture: (any DecodedPicture)?
        )
        var pieces: [Piece] = voiceParts.map { (nil, $0.file, $0.job, nil) }
        pieces += attachments.map { ($0.id, $0.file, $0.job, $0.picture) }
        if pieces.isEmpty { pieces = [(nil, nil, nil, nil)] }
        let ids = pieces.enumerated().map { place, piece in
            // All of them read like one message, so the text and the reply are at the start.
            let (stagedID, file, job, picture) = piece
            lastOutgoingID += 1
            outgoing.append(
                OutgoingMessage(
                    id: lastOutgoingID, chat: chat.id, text: place == 0 ? text : "",
                    mentions: place == 0 ? mentions : [:],
                    quote: place == 0 ? quote : nil,
                    attachment: file?.attachment ?? job?.kind, picture: picture,
                    ref: chat.ref, asGroup: chat.sendsAsGroup, owner: profile?.userID,
                    stagedID: stagedID, job: job, file: file))
            return lastOutgoingID
        }
        let isFullSize = isFullSize
        for item in attachments { item.job?.isFullSize = isFullSize }
        voiceParts = []
        attachments = []
        replyTarget = nil
        closeDraft()
        drafts[chat.id] = nil
        saveDrafts()
        ids.forEach(deliverInTurn)
        return ids.last
    }

    public func retry(_ id: OutgoingMessage.ID) {
        guard let index = place(of: id), outgoing[index].canRetry else { return }
        var message = outgoing.remove(at: index)
        message.state = .queued
        message.job?.repeatWork()
        outgoing.append(message)
        deliverInTurn(id)
    }

    /// Also deletes its file.
    public func removeOutgoing(_ id: OutgoingMessage.ID) {
        guard let index = place(of: id), outgoing[index].canRemove else { return }
        dispose(outgoing.remove(at: index))
        outgoingChanged()
    }

    func removeOutgoing(where isGone: (OutgoingMessage) -> Bool) {
        outgoing.filter(isGone).map(\.id).forEach(removeOutgoing)
    }

    private func dispose(_ message: OutgoingMessage) {
        message.job?.dispose(in: backend)
        if let file = message.file { Task { [backend] in await backend.discard(file) } }
    }

    /// The small picture again after a purge.
    public func loadPicture(for message: OutgoingMessage) async {
        guard message.picture == nil, let preview = message.file?.preview else { return }
        let picture = await decoded(preview, Self.bubblePixels)
        guard isLoaded, let index = place(of: message.id) else { return }
        outgoing[index].picture = picture
    }

    // MARK: Delivery

    /// One after the other in each chat. A failure lets the next one pass.
    private func deliverInTurn(_ id: OutgoingMessage.ID) {
        guard let chat = outgoing.first(where: { $0.id == id })?.chat else { return }
        let previous = deliveries[chat]
        deliveries[chat] = Task {
            await previous?.value
            await deliver(id)
            if !outgoing.contains(where: { $0.chat == chat && $0.isUnderway }) {
                deliveries[chat] = nil
            }
            outgoingChanged()
        }
    }

    private func deliver(_ id: OutgoingMessage.ID) async {
        do {
            guard let message = try await prepared(id) else { return }
            let entries = try await backend.send(
                message.text, mentions: message.mentions, file: message.file, to: message.ref,
                asGroup: message.asGroup, quoting: message.quote?.messageID)
            outgoing.removeAll { $0.id == id }
            // Dropped while the chats are purged. The next load reads it from the core.
            receive(CoreEvent(userID: message.owner, event: .newMessages(entries)))
        } catch {
            fail(id, error)
        }
    }

    /// Nil when it was removed, or has to wait until the app is back.
    private func prepared(_ id: OutgoingMessage.ID) async throws -> OutgoingMessage? {
        if let job = outgoing.first(where: { $0.id == id })?.job {
            let result = await job.result()
            guard let index = place(of: id) else { return nil }
            switch result {
            case .success(let file):
                outgoing[index].job = nil
                outgoing[index].file = file
                removeLeftovers()
            case .failure(let error):
                // iOS takes the encoder, protected files, and the store away from an app that left.
                guard !isLoaded, job.canRepeat else { throw error }
                job.repeatWork()
                outgoing[index].state = .parked
                return nil
            }
        }
        guard let index = place(of: id) else { return nil }
        guard !isCoreStopped else {
            outgoing[index].state = .parked
            return nil
        }
        outgoing[index].state = .sending
        return outgoing[index]
    }

    private func fail(_ id: OutgoingMessage.ID, _ error: any Error) {
        guard let index = place(of: id) else { return }
        let reason = Self.describe(error)
        outgoing[index].state = .failed(reason)
        if isLoaded, !conversations.contains(where: { $0.id == outgoing[index].chat }) {
            return removeOutgoing(id)
        }
        alert = ShellAlert(title: "Message not sent", message: reason)
    }

    private func place(of id: OutgoingMessage.ID) -> Int? {
        outgoing.firstIndex { $0.id == id }
    }

    // MARK: Leaving and coming back

    public var hasPendingSends: Bool {
        forwardsUnderway > 0 || outgoing.contains(where: \.isUnderway)
    }

    public func drainOutgoing() async {
        while hasPendingSends, !isCoreStopped, !Task.isCancelled {
            let (changes, change) = AsyncStream<Void>.makeStream()
            outgoingWaiters.append(change)
            for await _ in changes {}
        }
    }

    public func pauseOutgoing() {
        isCoreStopped = true
        outgoingChanged()
    }

    /// The chats are here again, so everything that waited for them goes on.
    func resumeOutgoing() {
        for message in outgoing where message.state == .parked {
            if let index = place(of: message.id) { outgoing[index].state = .queued }
            deliverInTurn(message.id)
        }
    }

    /// The files a purge had to leave for a submitted message.
    private func removeLeftovers() {
        guard mustRemoveLeftovers, !outgoing.contains(where: { $0.job != nil }) else { return }
        mustRemoveLeftovers = false
        Task { [backend] in await backend.removeExports(keepsCaptures: false) }
    }

    func outgoingChanged() {
        removeLeftovers()
        outgoingWaiters.forEach { $0.finish() }
        outgoingWaiters = []
    }
}

extension OutgoingMessage {
    /// On its way without anyone's help.
    fileprivate var isUnderway: Bool { state == .queued || state == .sending }
}
