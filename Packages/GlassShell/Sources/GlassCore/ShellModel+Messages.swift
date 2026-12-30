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

    /// Forwards from the open chat, then shows where it went. A message still names a file that the
    /// user deleted from this device, and the core would send it without the file and say nothing.
    public func forward(_ ids: [Message.ID], to target: Conversation) async {
        guard let source = selected, !ids.isEmpty else { return }
        let files = ids.compactMap { message($0)?.file?.source }
        await work(ids.count == 1 ? "Message not forwarded" : "Messages not forwarded") {
            generation in
            if !files.isEmpty {
                let areHere = try await self.current { try await self.backend.hasFiles(files) }
                guard areHere else { throw ChatFailure.fileRemoved }
            }
            let entries = try await self.current {
                try await self.backend.forward(
                    ids, from: source.ref, to: target.ref, asGroup: target.sendsAsGroup)
            }
            entries.forEach { self.apply($0, isArrival: true) }
            if entries.count < ids.count {
                self.alert = ShellAlert(
                    title: "Not everything was forwarded",
                    message: "\(entries.count) of \(ids.count) messages were sent.")
            }
            try self.requireSheet(generation)
            self.sheet = nil
            self.picked = nil
            self.select(target.id)
        }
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
