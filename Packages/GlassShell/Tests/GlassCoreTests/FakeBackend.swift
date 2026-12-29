// SPDX-License-Identifier: AGPL-3.0-only
import Dispatch
import Foundation
import Observation

@testable import GlassCore

/// Lets a test stop one backend call halfway and decide when it goes on.
final class Hold: Sendable {
    private let arrival = AsyncStream<Void>.makeStream()
    private let departure = AsyncStream<Void>.makeStream()

    func reached() async { for await _ in arrival.stream { return } }
    func release() { departure.continuation.finish() }

    func pass() async {
        arrival.continuation.yield()
        for await _ in departure.stream {}
    }
}

actor FakeBackend: ChatBackend {
    enum Call: Hashable {
        case start
        case conversations
        case page(String, Int64?)
        case send(String, String, Int64?)
        case markRead(String)
        case remove(String)
        case accept(String)
        case connect
        case invite(Int64)
    }

    nonisolated let events: AsyncStream<ChatEvent>
    nonisolated let emit: AsyncStream<ChatEvent>.Continuation
    private(set) var calls: [Call] = []
    private var profile: ChatProfile?
    private var list: [Conversation]
    private var pages: [Int64?: MessagePage] = [:]
    private var failures: [Call: ChatFailure] = [:]
    private var holds: [Call: Hold] = [:]
    private var sent: [ChatEntry] = []
    private var accepted: Conversation?

    init(
        conversations: [Conversation] = [],
        profile: ChatProfile? = ChatProfile(userID: 1, displayName: "me")
    ) {
        (events, emit) = AsyncStream.makeStream()
        list = conversations
        self.profile = profile
    }

    func hold(_ call: Call) -> Hold {
        let hold = Hold()
        holds[call] = hold
        return hold
    }

    func fail(_ call: Call, with failure: ChatFailure?) { failures[call] = failure }
    func set(conversations: [Conversation]) { list = conversations }
    func set(page: MessagePage, before cursor: Int64? = nil) { pages[cursor] = page }
    func set(sent: [ChatEntry]) { self.sent = sent }
    func set(accepted: Conversation) { self.accepted = accepted }

    private func record(_ call: Call) async throws {
        calls.append(call)
        if let hold = holds.removeValue(forKey: call) { await hold.pass() }
        if let failure = failures[call] { throw failure }
    }

    func start() async throws -> ChatProfile? {
        try await record(.start)
        return profile
    }

    func createProfile(displayName: String, fullName: String) async throws -> ChatProfile {
        guard displayName != "taken" else { throw ChatFailure.nameTaken }
        let created = ChatProfile(userID: 1, displayName: displayName, fullName: fullName)
        profile = created
        return created
    }

    func version() async throws -> String { "7.1.7.0" }

    func conversations() async throws -> [Conversation] {
        let snapshot = list
        try await record(.conversations)
        return snapshot
    }

    func page(of ref: ConversationRef, before cursor: Int64?) async throws -> MessagePage {
        try await record(.page(ref.id, cursor))
        return pages[cursor]
            ?? MessagePage(
                conversation: Conversation(ref: ref, name: ""), messages: [], cursor: nil,
                hasOlder: false)
    }

    func send(_ text: String, to ref: ConversationRef, quoting: Int64?) async throws -> [ChatEntry]
    {
        try await record(.send(text, ref.id, quoting))
        return sent
    }

    func delete(
        _ ids: [Int64], in ref: ConversationRef, forEveryone: Bool
    ) async throws
        -> [MessageRemoval]
    {
        ids.map { .gone(ref, id: $0) }
    }

    func markRead(_ ref: ConversationRef) async throws { try await record(.markRead(ref.id)) }

    func remove(_ conversation: Conversation) async throws {
        try await record(.remove(conversation.id))
        list.removeAll { $0.id == conversation.id }
    }

    func accept(_ conversation: Conversation) async throws -> Conversation {
        try await record(.accept(conversation.id))
        return accepted ?? conversation
    }

    func address() async throws -> InviteLink? { nil }
    func createAddress() async throws -> InviteLink { InviteLink(full: "f", short: "s") }
    func deleteAddress() async throws {}
    func createInvitation() async throws -> Conversation {
        Conversation(
            ref: .pending(9), name: "Invite link",
            status: .invite(InviteLink(full: "f", short: "s")))
    }
    func offer(for link: ConnectLink) async throws -> ConnectOffer {
        ConnectOffer(title: "Ann", detail: "", step: .open(GlassCoreTests.conversation(1)))
    }
    func connect(_ offer: ConnectOffer) async throws -> Conversation {
        try await record(.connect)
        return accepted ?? GlassCoreTests.conversation(1)
    }

    func createGroup(name: String) async throws -> Conversation {
        Conversation(ref: .group(5), name: name)
    }
    func members(of group: Int64) async throws -> [GroupMember] { [] }
    func invite(contact: Int64, to group: Int64) async throws { try await record(.invite(contact)) }
    func leave(group: Int64) async throws {}
}

extension ShellModel {
    convenience init(
        backend: any ChatBackend, requiresAuthentication: Bool = false,
        authenticate: @escaping Authenticate = { true }
    ) {
        self.init(
            isCoreLinked: true, requiresAuthentication: requiresAuthentication, backend: backend,
            authenticate: authenticate)
    }

    /// Waits for work the model started on its own, and fails the test instead of hanging. Checks
    /// again after each change to what `condition` read.
    func settle(until condition: () -> Bool) async -> Bool {
        let (changes, change) = AsyncStream<Void>.makeStream()
        change.finishAtDeadline()
        change.yield()
        for await _ in changes {
            if withObservationTracking(condition, onChange: { change.yield() }) { return true }
        }
        return condition()
    }
}

extension AsyncStream<Void>.Continuation {
    /// Ends a wait that would never end. The suite trait `.timeLimit` crashes the test runner of
    /// Swift 6.4.2 on Linux.
    func finishAtDeadline() {
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) { finish() }
    }
}
