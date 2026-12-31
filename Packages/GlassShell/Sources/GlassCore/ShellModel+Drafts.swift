// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

// What the user has not sent yet. The open chat has its draft in the composer, and `held` has the
// replies and attachments of all others. Both are saved for one profile at a time.

extension ShellModel {
    // MARK: Saving

    /// Saves soon, and at most twice a second while the user types.
    func draftsChanged() {
        guard draftKeeper != nil, draftOwner != nil, !isDraftSaveDue else { return }
        isDraftSaveDue = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            if self?.isDraftSaveDue == true { self?.saveDrafts() }
        }
    }

    /// Without an owner nothing was read yet, so nothing may be overwritten.
    func saveDrafts(waits: Bool = false) {
        isDraftSaveDue = false
        guard let draftOwner else { return }
        draftKeeper?.write(savedDrafts(of: draftOwner), waits: waits)
    }

    private func savedDrafts(of owner: Int64) -> SavedDrafts? {
        guard privacy.keepsDrafts else { return nil }
        var held = held
        if let selection, let composerDraft { held[selection] = composerDraft }
        let texts = drafts.filter { !$0.value.allSatisfy(\.isWhitespace) }
        guard !texts.isEmpty || !held.isEmpty else { return nil }
        let named = draftMentions.filter { texts[$0.key] != nil && !$0.value.isEmpty }
        return SavedDrafts(
            owner: owner, texts: texts, held: held, mentions: named.isEmpty ? nil : named)
    }

    private var composerDraft: HeldDraft? {
        var parts = voiceParts.compactMap(\.file)
        let ready = attachments.compactMap(\.file)
        // Without it, the recording is still going on, and only what is over can be kept.
        let first = ready.first ?? parts.popLast()
        let draft = HeldDraft(
            reply: replyTarget?.id ?? awaitedReply, attachment: first,
            parts: parts.isEmpty ? nil : parts,
            others: ready.count > 1 ? Array(ready.dropFirst()) : nil)
        return draft.isEmpty ? nil : draft
    }

    /// Reads them once, for the profile they belong to. After a purge they are still in memory.
    func loadDrafts(of owner: Int64) async throws {
        guard draftOwner != owner else { return }
        if draftOwner != nil { forgetDrafts() }
        let saved = try await current { await self.draftKeeper?.read() }
        draftOwner = owner
        guard let saved else { return }
        guard saved.owner == owner else { return saveDrafts() }
        let named = (saved.mentions ?? [:]).filter { drafts[$0.key] == nil }
        drafts.merge(saved.texts) { mine, _ in mine }
        draftMentions.merge(named) { mine, _ in mine }
        held.merge(saved.held) { mine, _ in mine }
        if !privacy.keepsDrafts { forgetDrafts() }
    }

    /// Before the store is replaced or erased, so that nothing is left when the app ends halfway. What
    /// is in memory stays. Returns the owner for `resumeDrafts`.
    func pauseDrafts() -> Int64? {
        dropHeldFiles()
        isDraftSaveDue = false
        draftKeeper?.write(nil, waits: true)
        defer { draftOwner = nil }
        return draftOwner
    }

    /// The store stayed as it was.
    func resumeDrafts(of owner: Int64?) {
        draftOwner = draftOwner ?? owner
        saveDrafts()
    }

    // MARK: Leaving and opening a chat

    /// Takes the reply and the attachment out of the composer. Decoded pictures and what is still being
    /// encrypted do not wait.
    func holdDraft() {
        guard privacy.keepsDrafts, let selection, let composerDraft else { return }
        held[selection] = composerDraft
        attachments.removeAll { $0.file != nil }
        voiceParts.removeAll { $0.file != nil }
    }

    /// Puts them back into the composer.
    func takeUpDraft(of chat: Conversation) {
        guard chat.canSend, attachments.isEmpty,
            let draft = held.removeValue(forKey: chat.id)
        else { return }
        if let file = draft.attachment {
            attachments = ([file] + (draft.others ?? [])).map { newItem(.ready($0)) }
            voiceParts = (draft.parts ?? []).map { part in
                let seconds = if case .voice(let seconds) = part.kind { seconds } else { 0 }
                return VoicePart(seconds: seconds, file: part)
            }
            let parts = (draft.parts ?? []).map(\.source)
            for item in attachments { Task { await showHeld(item.id, with: parts) } }
        }
        if let reply = draft.reply {
            awaitedReply = reply
            Task { await findReply(reply, in: chat) }
        }
    }

    /// `parts` are those of a long recording, which is worth nothing without all of them.
    private func showHeld(_ id: StagedItem.ID, with parts: [FileSource]) async {
        guard let file = attachments.first(where: { $0.id == id })?.file else { return }
        let isHere = try? await current {
            try await self.backend.hasFiles(parts + [file.source])
        }
        guard attachments.contains(where: { $0.id == id }) else { return }
        guard isHere != false else { return discardAttachment(id) }
        guard let preview = file.preview else { return }
        let picture = await decoded(preview, Self.bubblePixels)
        guard let index = attachments.firstIndex(where: { $0.id == id }) else { return }
        attachments[index].decoded = attachments[index].decoded ?? picture
    }

    /// Without the message there is nothing left to answer.
    private func findReply(_ id: Message.ID, in chat: Conversation) async {
        let found: Message?
        do {
            found = try await current { try await self.backend.info(of: id, in: chat.ref).message }
        } catch is CancellationError {
            return
        } catch {
            found = nil
        }
        guard awaitedReply == id, selection == chat.id else { return }
        replyTarget = found?.isDeleted == false ? found : nil
    }

    // MARK: Forgetting

    /// Everything, here and in the store. Its files go as well.
    func forgetDrafts() {
        dropHeldFiles()
        discardAttachment()
        replyTarget = nil
        (drafts, held, draftLines) = ([:], [:], [:])
        isDraftSaveDue = false
        draftKeeper?.write(nil, waits: true)
    }

    func forgetDraft(of id: Conversation.ID) {
        drafts[id] = nil
        held.removeValue(forKey: id)?.files.forEach(discard)
        if id == selection {
            discardAttachment()
            (replyTarget, editTarget) = (nil, nil)
            draftResets += 1
        }
        saveDrafts()
        showDraftLines()
    }

    /// The core can give the ID of a deleted chat to a new one, and a closed one has no composer.
    func forgetDraftsOfLostChats() {
        let known = Set(conversations.filter { !$0.isClosed }.map(\.id))
        Set(drafts.keys).union(held.keys).union(selection.map { [$0] } ?? [])
            .subtracting(known).filter(hasDraft).forEach(forgetDraft)
    }

    func hasDraft(_ id: Conversation.ID) -> Bool {
        drafts[id] != nil || held[id] != nil
            || id == selection && (composerDraft != nil || isStaging)
    }

    /// Only the open chat keeps what is in its composer.
    func stopKeepingDrafts() {
        dropHeldFiles()
        held = [:]
        drafts = drafts.filter { $0.key == selection }
        saveDrafts(waits: true)
        showDraftLines()
    }

    /// The attachments of all chats that are not open.
    func dropHeldFiles() {
        held.values.flatMap(\.files).forEach(discard)
        held = held.compactMapValues { draft in
            draft.reply.map { HeldDraft(reply: $0, attachment: nil) }
        }
        draftsChanged()
        showDraftLines()
    }

    private func discard(_ file: StagedFile) {
        Task { [backend] in await backend.discard(file) }
    }

    // MARK: Chat list

    /// The open chat shows its draft in the composer, so typing never redraws the list.
    func showDraftLines() {
        var lines = held.compactMapValues { $0.label }
        for (id, text) in drafts where !text.allSatisfy(\.isWhitespace) {
            lines[id] = text.prefix(Self.draftLineLength)
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        if let selection { lines[selection] = nil }
        if lines != draftLines { draftLines = lines }
    }

    private static let draftLineLength = 200
}
