// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

// Search and selection in the open chat.

/// A search in the open chat, newest results last, like the chat itself.
public struct ThreadSearch: Equatable, Sendable {
    /// What `results` were found with. Empty before the first search.
    public internal(set) var text = ""
    public internal(set) var results: ChatThread

    init(chat: Conversation.ID) {
        results = ChatThread(id: chat)
        results.isLoading = false
    }
}

/// What can be done with all picked messages at once.
public struct PickedActions: Equatable, Sendable {
    public let count: Int
    public let canForward: Bool
    public let canDeleteForEveryone: Bool
    /// What people wrote in them, one message after the other. Nil when that is nothing.
    public let copyText: String?

    public var canCopy: Bool { copyText != nil }

    init(_ actions: [MessageActions], texts: [String]) {
        count = actions.count
        copyText = texts.isEmpty ? nil : texts.joined(separator: "\n")
        canForward = !actions.isEmpty && actions.allSatisfy(\.canForward)
        canDeleteForEveryone = !actions.isEmpty && actions.allSatisfy(\.canDeleteForEveryone)
    }
}

extension ShellModel {
    /// The search results, or the chat while nothing is searched for.
    public var shownThread: ChatThread? {
        if let search, !search.text.isEmpty { search.results } else { thread }
    }

    /// A message of the open chat. A result can be older than everything the chat has loaded.
    func message(_ id: Message.ID) -> Message? {
        thread?.messages.first { $0.id == id } ?? search?.results.messages.first { $0.id == id }
    }

    // MARK: Search

    public func beginSearch() {
        guard let chat = selected, chat.ref.hasMessages, search == nil else { return }
        search = ThreadSearch(chat: chat.id)
        picked = nil
        mediaPanel.close()
    }

    public func endSearch() {
        search = nil
        picked = nil
    }

    /// The core compares without case, for Latin letters only, and takes `%` and `_` as wildcards.
    public func find(_ text: String) async {
        guard let chat = selected, search != nil else { return }
        let text = text.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard text != search?.text else { return }
        var next = ThreadSearch(chat: chat.id)
        next.text = text
        next.results.isLoading = !text.isEmpty
        search = next
        picked = picked.map { _ in [] }
        guard !text.isEmpty else { return }
        await readResults(of: chat, text, before: nil)
    }

    @discardableResult
    public func loadOlderShown() -> Task<Void, Never>? {
        guard let search, !search.text.isEmpty else { return loadOlder() }
        guard search.results.hasOlder, !search.results.isLoading,
            let cursor = search.results.cursor, let chat = selected
        else { return nil }
        self.search?.results.isLoading = true
        return Task { await readResults(of: chat, search.text, before: cursor) }
    }

    /// An answer to an older search is dropped.
    private func readResults(of chat: Conversation, _ text: String, before cursor: Int64?) async {
        func isCurrent() -> Bool {
            search?.text == text && search?.results.id == chat.id
                && search?.results.cursor == cursor
        }
        await perform("Could not search") {
            let page: MessagePage
            do {
                page = try await self.current {
                    try await self.backend.page(of: chat.ref, before: cursor, matching: text)
                }
            } catch {
                guard isCurrent() else { throw CancellationError() }
                self.search?.results.isLoading = false
                throw error
            }
            guard isCurrent() else { return }
            self.search?.results.messages.insert(contentsOf: page.messages, at: 0)
            self.search?.results.cursor = page.cursor
            self.search?.results.hasOlder = page.hasOlder
            self.search?.results.isLoading = false
        }
    }

    // MARK: Selection

    public func beginPicking(_ message: Message) {
        replyTarget = nil
        editTarget = nil
        mediaPanel.close()
        picked = [message.id]
    }

    public func togglePick(_ message: Message) {
        guard message.isBubble, picked != nil else { return }
        if picked?.remove(message.id) == nil { picked?.insert(message.id) }
    }

    public func endPicking() { picked = nil }

    /// In the order of the chat, which is also the order they are forwarded in.
    public var pickedMessages: [Message] {
        guard let picked, !picked.isEmpty else { return [] }
        return shownThread?.messages.filter { picked.contains($0.id) } ?? []
    }

    public var pickedActions: PickedActions? {
        guard picked != nil, let chat = selected else { return nil }
        let messages = pickedMessages
        return PickedActions(
            messages.map { MessageActions(for: $0, in: chat) },
            texts: messages.compactMap(sharedText))
    }

    public func forwardPicked() {
        guard pickedActions?.canForward == true else { return }
        sheet = .forward(pickedMessages.map(\.id))
    }

    @discardableResult
    public func deletePicked(forEveryone: Bool) -> Task<Void, Never>? {
        guard let actions = pickedActions, !forEveryone || actions.canDeleteForEveryone else {
            return nil
        }
        let ids = pickedMessages.map(\.id)
        picked = nil
        return delete(ids, forEveryone: forEveryone)
    }

    // MARK: Sharing

    /// Text goes to the clipboard and the share sheet from memory.
    public func sharedText(of message: Message) -> String? {
        message.copyText.map(privacy.outgoing)
    }

    /// The file of the message for the system's share sheet: a photo from memory, or a decrypted
    /// copy that is deleted with the sheet.
    public func loadShared(_ id: Message.ID) async {
        guard let message = message(id) else { return }
        if message.opensAsPhoto { await loadPhoto(id) } else { await loadFile(id) }
    }
}
