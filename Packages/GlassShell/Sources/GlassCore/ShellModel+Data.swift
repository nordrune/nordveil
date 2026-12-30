// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

// Privacy options, tags, local data, and what the servers do.

extension ShellModel {
    // MARK: Privacy

    public func set(_ options: PrivacyOptions) async {
        await work("Could not save the setting") { _ in
            try await self.current { try await self.backend.set(options) }
            self.privacy = options
            self.revealed = []
            if options.keepsDrafts { self.draftsChanged() } else { self.stopKeepingDrafts() }
        }
    }

    // MARK: Local data

    public func loadLocalData() async {
        await perform("Could not read the chat data") {
            self.content.retention = try await self.currentSheet {
                try await self.backend.retention()
            }
            self.content.usage = try await self.currentSheet { try await self.backend.fileUsage() }
        }
    }

    /// A shorter time deletes the older messages of every chat without its own setting at once.
    public func setRetention(_ seconds: Int) async {
        await work("Could not change the setting") { generation in
            try await self.current { try await self.backend.setRetention(seconds) }
            if let ref = self.selected?.ref {
                self.receive(.stale(ref))
            } else {
                await self.refresh()
            }
            try self.requireSheet(generation)
            self.content.retention = seconds
            self.content.usage = try await self.currentSheet {
                try await self.backend.fileUsage()
            }
        }
    }

    /// The messages stay. Pictures that are already decoded go as well.
    public func removeAllFiles() async {
        await work("Could not delete all files") { generation in
            try await self.current { await self.drainOutgoing() }
            self.discardAttachment()
            self.dropHeldFiles()
            self.showDraftLines()
            self.removeOutgoing { $0.attachment != nil }
            var failure: (any Error)?
            do {
                try await self.current { try await self.backend.removeAllFiles() }
            } catch {
                failure = error
            }
            if let selection = self.selection { self.forgetMessages(of: selection) }
            try self.requireSheet(generation)
            self.content.usage = try await self.currentSheet {
                try await self.backend.fileUsage()
            }
            if let failure { throw failure }
        }
    }

    // MARK: Servers

    /// For the button in the chat list. A failure leaves the last answer.
    public func refreshSubscriptions() async {
        guard stage == .ready, gate.showsContent else { return }
        await perform(nil) {
            self.subscriptions = try await self.current { try await self.backend.subscriptions() }
        }
    }

    public func loadServerStats(isQuiet: Bool = false) async {
        await perform(isQuiet ? nil : "Could not read the servers") {
            self.content.stats = try await self.currentSheet {
                try await self.backend.serverStats()
            }
        }
    }

    public func resetServerStats() async {
        await work("Could not reset the counters") { _ in
            try await self.current { try await self.backend.resetServerStats() }
            self.content.stats = try await self.currentSheet {
                try await self.backend.serverStats()
            }
        }
    }

    // MARK: Tags

    /// Creates a tag, or changes the one with this ID. A chat gets its new tag at once.
    @discardableResult
    public func save(
        _ draft: ChatTag.Draft, as id: ChatTag.ID?, for chat: Conversation? = nil
    ) async -> Bool {
        let draft = draft.trimmed
        guard draft.isValid(among: tags, editing: id) else { return false }
        return await work("Could not save the tag") { _ in
            guard let id else {
                let known = Set(self.tags.map(\.id))
                self.tags = try await self.current { try await self.backend.createTag(draft) }
                let created = self.tags.first { !known.contains($0.id) }
                if let chat, let created { try await self.assign(chat.tags + [created.id], chat) }
                return
            }
            try await self.current { try await self.backend.updateTag(id, draft) }
            self.tags = self.tags.map {
                $0.id == id ? ChatTag(id: id, emoji: draft.emoji, text: draft.text) : $0
            }
        }
    }

    public func deleteTag(_ id: ChatTag.ID) async {
        await work("Could not delete the tag") { _ in
            try await self.current { try await self.backend.deleteTag(id) }
            self.tags.removeAll { $0.id == id }
            if self.filter == .tag(id) { self.filter = .all }
            self.conversations = self.conversations.map { chat in
                var chat = chat
                chat.tags.removeAll { $0 == id }
                return chat
            }
        }
    }

    /// Shows the new order at once, and the old one again when the core refuses.
    public func moveTags(from source: IndexSet, to target: Int) async {
        let old = tags
        var next = old.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        let moved = source.filter(old.indices.contains).map { old[$0] }
        next.insert(contentsOf: moved, at: target - source.count { $0 < target })
        await work("Could not move the tag") { _ in
            self.tags = next
            do {
                try await self.current { try await self.backend.reorderTags(next.map(\.id)) }
            } catch let error where !(error is CancellationError) {
                self.tags = old
                throw error
            }
        }
    }

    public func toggleTag(_ id: ChatTag.ID, of chat: Conversation) async {
        let next = chat.tags.contains(id) ? chat.tags.filter { $0 != id } : chat.tags + [id]
        await work("Could not change the tags") { _ in try await self.assign(next, chat) }
    }

    private func assign(_ ids: [ChatTag.ID], _ chat: Conversation) async throws {
        let tags = try await current { try await self.backend.setTags(ids, for: chat.ref) }
        edit(chat.id) { $0.tags = tags }
    }
}
