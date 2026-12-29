// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// The running core as this package sees it: text in, JSON out.
public protocol CoreLink: Sendable {
    var events: AsyncStream<ChatEvent> { get }
    /// Opens the database once. Later calls return the same paths, and repeat a failed reopen.
    func open() async throws -> CorePaths
    /// Releases the database files until `reopenStore`, whatever state the core is in.
    func closeStore() async throws
    func reopenStore() async throws
    func exchange(_ command: String) async throws -> Data
}

/// `ChatBackend` on the real core. Holds the user ID and nothing else.
public actor ChatClient: ChatBackend {
    static let pageSize = 60
    /// Upstream's app gives sends and receipts the same time to finish.
    static let suspendGraceMicroseconds = 15_000_000

    public nonisolated let events: AsyncStream<ChatEvent>
    private let link: any CoreLink
    private var userID: Int64?
    private var isConfigured = false
    private var starting: Task<Void, any Error>?
    private var mustActivate = false

    public init(link: any CoreLink) {
        self.link = link
        events = link.events
    }

    // MARK: Lifecycle

    public func start() async throws -> ChatProfile? {
        let paths = try await link.open()
        if !isConfigured {
            // The core wants both of these before it starts.
            try await run(.setFilePaths(paths))
            try await run(.encryptLocalFiles)
            isConfigured = true
        }
        try await activateIfNeeded()
        do {
            let profile = try await ask(.showActiveUser, ActiveUserReply.self).profile
            try await activateUser(profile)
            return profile
        } catch ChatFailure.noActiveUser {
            return nil
        }
    }

    public func createProfile(displayName: String, fullName: String) async throws -> ChatProfile {
        let command = WireCommand.createUser(displayName: displayName, fullName: fullName)
        let profile = try await ask(command, ActiveUserReply.self).profile
        try await activateUser(profile)
        return profile
    }

    /// The ID is kept only after the start, because a core that never started reports no suspension.
    private func activateUser(_ profile: ChatProfile) async throws {
        let start = Task {
            try await run(.start)
            userID = profile.userID
        }
        starting = start
        defer { starting = nil }
        try await start.value
        try await activateIfNeeded()
    }

    /// True when the core accepted the command and will report `.suspended`.
    public func suspend() async -> Bool {
        // A start that loses its database halfway leaves the core running without connections.
        try? await starting?.value
        guard userID != nil else { return false }
        do {
            try await run(.suspend(microseconds: Self.suspendGraceMicroseconds))
            return true
        } catch {
            return false
        }
    }

    /// Stops at once and closes the database. The core reports no `.suspended` for this.
    public func stopNow() async {
        if starting != nil { mustActivate = true }
        if userID != nil { try? await run(.suspend(microseconds: 0)) }
        await closeStore()
    }

    /// The link reports a failure. Nothing better can be done on the way to the background.
    public func closeStore() async {
        try? await link.closeStore()
    }

    /// Opens the database, then wakes the core. After a failure, `start` tries both again.
    public func resume() async throws {
        if userID != nil { mustActivate = true }
        try await link.reopenStore()
        try await activateIfNeeded()
    }

    /// Does nothing before a profile exists, because the core refuses it then.
    private func activateIfNeeded() async throws {
        guard mustActivate, userID != nil else { return }
        try await run(.activate)
        mustActivate = false
    }

    public func version() async throws -> String {
        try await ask(.version, VersionReply.self).versionInfo.version
    }

    // MARK: Chats

    public func conversations() async throws -> [Conversation] {
        try await ask(.chats(user: user()), ChatsReply.self).conversations
    }

    public func page(of ref: ConversationRef, before cursor: Int64?) async throws -> MessagePage {
        let command = WireCommand.chat(ref, before: cursor, count: Self.pageSize)
        let chat = try await ask(command, ChatReply.self).chat
        guard let conversation = chat.conversation else { throw ChatFailure.notFound }
        return MessagePage(
            conversation: conversation,
            messages: chat.items.compactMap(\.message),
            cursor: chat.items.first?.id,
            hasOlder: chat.items.count >= Self.pageSize
        )
    }

    public func send(
        _ text: String, to ref: ConversationRef, quoting: Int64?
    ) async throws -> [ChatEntry] {
        try await ask(.send(ref, text: text, quoting: quoting), ItemsReply.self).entries
    }

    public func delete(
        _ ids: [Int64], in ref: ConversationRef, forEveryone: Bool
    ) async throws -> [MessageRemoval] {
        let command = WireCommand.deleteMessages(ref, ids: ids, forEveryone: forEveryone)
        return try await ask(command, DeletionsReply.self).removals
    }

    public func markRead(_ ref: ConversationRef) async throws {
        try await run(.markRead(ref))
    }

    public func remove(_ conversation: Conversation) async throws {
        if case .request(.contact(let request)) = conversation.status {
            return try await run(.rejectContact(request: request))
        }
        if case .group(let id) = conversation.ref, conversation.group?.mustLeaveBeforeDelete == true
        {
            try await run(.leaveGroup(id))
        }
        try await run(.deleteChat(conversation.ref))
    }

    public func accept(_ conversation: Conversation) async throws -> Conversation {
        switch (conversation.status, conversation.ref) {
        case (.request(.contact(let request)), _):
            return try await contact(.acceptContact(request: request))
        case (.request(.member), .contact(let id)):
            return try await contact(.acceptMemberContact(id))
        case (.request(.group), .group(let id)):
            return try await ask(.joinGroup(id), GroupReply.self).groupInfo.conversation
        case (.prepared, .contact):
            return try await contact(.connectPrepared(conversation.ref))
        case (.prepared, .group):
            return try await ask(.connectPrepared(conversation.ref), GroupReply.self).groupInfo
                .conversation
        default:
            return conversation
        }
    }

    // MARK: Links

    public func address() async throws -> InviteLink? {
        do {
            return try await ask(.showAddress(user: user()), AddressReply.self)
                .contactLink.connLinkContact
        } catch ChatFailure.noAddress {
            return nil
        }
    }

    public func createAddress() async throws -> InviteLink {
        try await ask(.createAddress(user: user()), AddressCreatedReply.self).connLinkContact
    }

    public func deleteAddress() async throws {
        try await run(.deleteAddress(user: user()))
    }

    public func createInvitation() async throws -> Conversation {
        try await ask(.createInvitation(user: user()), InvitationReply.self).connection.conversation
    }

    public func offer(for link: ConnectLink) async throws -> ConnectOffer {
        try await ask(.plan(user: user(), link), PlanReply.self).offer.get()
    }

    public func connect(_ offer: ConnectOffer) async throws -> Conversation {
        let user = try user()
        switch offer.step {
        case .open(let conversation):
            return conversation
        case .reconnect(let id):
            return try await contact(.reconnect(user: user, contact: id))
        case .connect(let link):
            let reply = try await ask(.connect(user: user, link), ConnectReply.self)
            guard let chat = reply.connection?.conversation ?? reply.contact?.conversation else {
                throw ChatFailure.unreadableReply
            }
            return chat
        case .prepareContact(let link, let data):
            return try await startPrepared(.prepareContact(user: user, link, data))
        case .prepareGroup(let link, let data, let direct):
            return try await startPrepared(
                .prepareGroup(user: user, link, direct: direct, data))
        }
    }

    /// Upstream's two steps: the chat exists first, so a failed connection can be retried from it.
    private func startPrepared(_ command: WireCommand) async throws -> Conversation {
        guard let chat = try await ask(command, ChatReply.self).chat.conversation else {
            throw ChatFailure.unreadableReply
        }
        return try await accept(chat)
    }

    // MARK: Groups

    public func createGroup(name: String) async throws -> Conversation {
        try await ask(.createGroup(user: user(), name: name), GroupReply.self)
            .groupInfo.conversation
    }

    public func members(of group: Int64) async throws -> [GroupMember] {
        try await ask(.members(group: group), MembersReply.self).group.members.map(\.member)
    }

    public func invite(contact: Int64, to group: Int64) async throws {
        try await run(.addMember(group: group, contact: contact))
    }

    public func leave(group: Int64) async throws {
        try await run(.leaveGroup(group))
    }

    // MARK: Transport

    private func user() throws -> Int64 {
        guard let userID else { throw ChatFailure.noActiveUser }
        return userID
    }

    private func contact(_ command: WireCommand) async throws -> Conversation {
        try await ask(command, ContactReply.self).contact.conversation
    }

    private func run(_ command: WireCommand) async throws {
        _ = try await ask(command, DoneReply.self)
    }

    private func ask<Body: WireBody>(
        _ command: WireCommand, _ body: Body.Type
    ) async throws -> Body {
        try WireReply.decode(body, from: await link.exchange(command.text))
    }
}
