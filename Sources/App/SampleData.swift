// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import GlassCore

/// Layout fixtures for builds without the core. A linked build never creates this.
actor SampleBackend: ChatBackend {
    nonisolated let events = AsyncStream<ChatEvent> { _ in }

    #if DEBUG
        private var chats = SampleBackend.fixtures
    #else
        private var chats: [Conversation] = []
    #endif
    private var nextID: Int64 = 100

    func start() async throws -> ChatProfile? { ChatProfile(userID: 0, displayName: "Sample") }

    func createProfile(displayName: String, fullName: String) async throws -> ChatProfile {
        ChatProfile(userID: 0, displayName: displayName, fullName: fullName)
    }

    func version() async throws -> String { throw Self.unavailable }
    func conversations() async throws -> [Conversation] { chats }

    func page(of ref: ConversationRef, before cursor: Int64?) async throws -> MessagePage {
        guard let chat = chats.first(where: { $0.ref == ref }) else { throw ChatFailure.notFound }
        return MessagePage(
            conversation: chat, messages: Self.messages, cursor: nil, hasOlder: false)
    }

    func send(_ text: String, to ref: ConversationRef, quoting: Int64?) async throws -> [ChatEntry]
    {
        guard let chat = chats.first(where: { $0.ref == ref }) else { throw ChatFailure.notFound }
        nextID += 1
        let message = Message(
            id: nextID, body: .text(text), isOutgoing: true, sentAt: .now, delivery: .sent)
        return [ChatEntry(conversation: chat, itemID: nextID, message: message)]
    }

    func delete(
        _ ids: [Int64], in ref: ConversationRef, forEveryone: Bool
    ) async throws
        -> [MessageRemoval]
    {
        ids.map { .gone(ref, id: $0) }
    }

    func markRead(_ ref: ConversationRef) async throws {}
    func remove(_ conversation: Conversation) async throws {
        chats.removeAll { $0.id == conversation.id }
    }
    func accept(_ conversation: Conversation) async throws -> Conversation {
        throw Self.unavailable
    }

    func address() async throws -> InviteLink? { nil }
    func createAddress() async throws -> InviteLink { throw Self.unavailable }
    func deleteAddress() async throws { throw Self.unavailable }
    func createInvitation() async throws -> Conversation { throw Self.unavailable }
    func offer(for link: ConnectLink) async throws -> ConnectOffer { throw Self.unavailable }
    func connect(_ offer: ConnectOffer) async throws -> Conversation { throw Self.unavailable }
    func createGroup(name: String) async throws -> Conversation { throw Self.unavailable }
    func members(of group: Int64) async throws -> [GroupMember] { [] }
    func invite(contact: Int64, to group: Int64) async throws { throw Self.unavailable }
    func leave(group: Int64) async throws { throw Self.unavailable }

    private static let unavailable = ChatFailure.other("core not linked")

    private static let messages = [
        Message(
            id: 1, body: .text("This is layout sample data."), isOutgoing: false,
            sender: "Sample", sentAt: .now.addingTimeInterval(-120)),
        Message(
            id: 2, body: .text("Nothing here was sent."), isOutgoing: true,
            sentAt: .now.addingTimeInterval(-60), delivery: .delivered,
            quote: .init(messageID: 1, sender: "Sample", text: "This is layout sample data.")),
    ]

    #if DEBUG
        private static let fixtures = [
            Conversation(
                ref: .contact(1), name: "Sample contact", lastActivity: .now, unread: 1,
                preview: messages[1], lastItemID: 2),
            Conversation(
                ref: .group(1), name: "Sample group",
                lastActivity: .now.addingTimeInterval(-3_600), preview: messages[0], lastItemID: 2),
            Conversation(
                ref: .contact(2), name: "Sample request", status: .request(.contact(1)),
                lastActivity: .now.addingTimeInterval(-7_200)),
        ]
    #endif
}
