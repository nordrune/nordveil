// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

// Editing, reactions, forwarding, and message info in the open chat, and the quick actions of the
// chat list.

extension ShellModel {
    // MARK: Open chat

    public func actions(for message: Message) -> MessageActions? {
        selected.map { MessageActions(for: message, in: $0) }
    }

    public func reply(to message: Message) {
        endSearch()
        editTarget = nil
        replyTarget = message
        wantsReplyFocus = true
    }

    public func beginEditing(_ message: Message) {
        endSearch()
        replyTarget = nil
        discardAttachment()
        editTarget = message
    }

    /// Adds the reaction, or takes it back.
    @discardableResult
    public func react(_ emoji: String, to message: Message) -> Task<Void, Never>? {
        guard let chat = selected,
            let current = self.message(message.id),
            MessageActions(for: current, in: chat).reactions.contains(emoji)
        else { return nil }
        let isOn = !current.reactions.contains { $0.emoji == emoji && $0.isMine }
        if isOn { reactionOptions.promote(emoji) }
        return Task {
            await perform("Reaction not sent") {
                let entry = try await self.current {
                    try await self.backend.react(emoji, isOn, to: message.id, in: chat.ref)
                }
                if let entry { self.apply(entry) }
            }
        }
    }

    /// Chats that can take a forwarded message, notes first.
    public var forwardTargets: [Conversation] {
        let open = conversations.filter(\.canSend)
        return open.filter(\.ref.isNotes) + open.filter { !$0.ref.isNotes }
    }

    /// Forwards from the open chat, one chat after the other, because the core encrypts and uploads
    /// the files again for each. The sheet closes when everyone has everything, and otherwise it
    /// keeps the chats that failed. A single one opens, to show where the messages went.
    ///
    /// A message still names a file that the user deleted from this device, and the core would send
    /// it without the file and say nothing.
    public func forward(_ ids: [Message.ID], to targets: [Conversation]) async {
        guard let source = selected, !ids.isEmpty, !isWorking else { return }
        let owner = profile?.userID
        let files = ids.compactMap { message($0)?.file?.source }
        var run = content.forward.flatMap { $0.messages == ids ? $0 : nil } ?? ForwardRun(ids)
        let round = run.add(targets)
        guard !round.isEmpty else { return }
        forwardsUnderway += 1
        defer {
            forwardsUnderway -= 1
            outgoingChanged()
        }
        await work(ForwardRun.failure(ids.count)) { generation in
            if !files.isEmpty {
                let areHere = try await self.backend.hasFiles(files)
                guard areHere else { throw ChatFailure.fileRemoved }
            }
            for id in round {
                await self.forward(to: id, from: source.ref, owner: owner, &run, generation)
            }
            self.unreportedForward = (run, round)
            self.reportForward()
            try self.requireSheet(generation)
            guard run.failed.isEmpty else { return }
            self.sheet = nil
            self.content.forward = nil
            self.picked = nil
            if run.stops.count == 1 { self.select(run.stops[0].id) }
        }
    }

    /// Goes on when the sheet is closed or the app is left, like a message that was submitted. Once
    /// the core has stopped, the chats that are left count as failed.
    private func forward(
        to id: Conversation.ID, from source: ConversationRef, owner: Int64?,
        _ run: inout ForwardRun, _ generation: Int
    ) async {
        guard let stop = run.stops.first(where: { $0.id == id }) else { return }
        func set(_ state: ForwardRun.State) {
            run.set(state, for: id)
            if generation == sheetGeneration { content.forward = run }
        }
        guard !isCoreStopped else { return set(.failed("The app was left before this was sent.")) }
        set(.sending)
        do {
            let entries = try await backend.forward(
                run.messages, from: source, to: stop.ref, asGroup: stop.asGroup)
            receive(CoreEvent(userID: owner, event: .newMessages(entries)))
            set(.sent(entries.count))
        } catch {
            set(.failed(Self.describe(error)))
        }
    }

    /// Tells what was not forwarded, by the names of the chats. After a purge that waits until they
    /// are here again.
    func reportForward() {
        guard isLoaded, let (run, chats) = unreportedForward else { return }
        unreportedForward = nil
        let report = run.report(on: chats) { id in conversations.first { $0.id == id }?.name }
        if let report { alert = report }
    }

    public func loadMessageInfo(_ id: Message.ID) async {
        guard let chat = selected else { return }
        await perform("Could not read the message") {
            self.content.message = try await self.currentSheet {
                try await self.backend.info(of: id, in: chat.ref)
            }
        }
    }

    // MARK: Chat list

    @discardableResult
    public func toggleUnread(_ chat: Conversation) -> Task<Void, Never>? {
        guard chat.ref.hasMessages else { return nil }
        return act(on: chat, "Could not change the chat") {
            if chat.isUnread {
                try await self.current { try await self.backend.read(chat) }
            } else {
                try await self.current { try await self.backend.setUnread(true, chat.ref) }
            }
            self.edit(chat.id) {
                $0.unread = max(0, $0.unread - chat.unread)
                $0.isMarkedUnread = !chat.isUnread
            }
        }
    }

    @discardableResult
    public func toggleMute(_ chat: Conversation) -> Task<Void, Never>? {
        guard var settings = chat.settings else { return nil }
        settings.alerts = chat.isMuted ? .all : .none
        return act(on: chat, "Could not change the chat") { [settings] in
            try await self.current { try await self.backend.set(settings, for: chat.ref) }
            self.edit(chat.id) { $0.settings = settings }
        }
    }
}

extension MessageBackend {
    /// Clears both the counter and the mark. The core keeps them apart.
    func read(_ chat: Conversation) async throws {
        if chat.unread > 0 { try await markRead(chat.ref) }
        if chat.isMarkedUnread { try await setUnread(false, chat.ref) }
    }
}
