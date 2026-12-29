// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// Everything the shell asks of a chat engine.
public protocol ChatBackend: Sendable {
    /// Changes the engine reports on its own. One consumer.
    var events: AsyncStream<ChatEvent> { get }

    /// Opens the database and starts receiving. Nil means there is no profile yet.
    func start() async throws -> ChatProfile?
    func createProfile(displayName: String, fullName: String) async throws -> ChatProfile
    func version() async throws -> String

    func conversations() async throws -> [Conversation]
    func page(of ref: ConversationRef, before cursor: Int64?) async throws -> MessagePage
    func send(_ text: String, to ref: ConversationRef, quoting: Int64?) async throws -> [ChatEntry]
    func delete(
        _ ids: [Int64], in ref: ConversationRef, forEveryone: Bool
    ) async throws
        -> [MessageRemoval]
    func markRead(_ ref: ConversationRef) async throws
    func remove(_ conversation: Conversation) async throws

    /// Accepts a request or invitation, or starts a prepared chat.
    func accept(_ conversation: Conversation) async throws -> Conversation

    func address() async throws -> InviteLink?
    func createAddress() async throws -> InviteLink
    func deleteAddress() async throws
    func createInvitation() async throws -> Conversation
    func offer(for link: ConnectLink) async throws -> ConnectOffer
    func connect(_ offer: ConnectOffer) async throws -> Conversation

    func createGroup(name: String) async throws -> Conversation
    func members(of group: Int64) async throws -> [GroupMember]
    func invite(contact: Int64, to group: Int64) async throws
    func leave(group: Int64) async throws
}
