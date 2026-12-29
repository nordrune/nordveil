// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Observation

/// The open conversation's messages, oldest first.
public struct ChatThread: Equatable, Sendable {
    public let id: Conversation.ID
    public internal(set) var messages: [Message] = [] {
        didSet { rows = ThreadRow.rows(for: messages) }
    }
    public private(set) var rows: [ThreadRow] = []
    public internal(set) var hasOlder = false
    public internal(set) var isLoading = true
    var cursor: Int64?

    init(id: Conversation.ID) {
        self.id = id
    }

    mutating func upsert(_ message: Message) {
        if let index = messages.lastIndex(where: { $0.id == message.id }) {
            messages[index] = message.replacing(messages[index])
        } else {
            messages.append(message)
        }
    }
}

public struct ShellAlert: Equatable, Sendable {
    public let title: String
    public let message: String
}

/// Root state of the shell. Decrypted content lives only here and only while the gate allows it.
@MainActor
@Observable
public final class ShellModel {
    public typealias Authenticate = @Sendable () async -> Bool

    public enum Stage: Equatable, Sendable {
        case starting
        case needsProfile
        case ready
        case failed(String)
    }

    public enum Sheet: Hashable, Identifiable, Sendable {
        case connect
        case newGroup
        case settings
        case group(Int64)

        public var id: Self { self }
    }

    public private(set) var stage = Stage.starting
    public private(set) var profile: ChatProfile?
    public private(set) var conversations: [Conversation] = [] {
        didSet { filter() }
    }
    public private(set) var sections = ChatList.Sections(requests: [], chats: [])
    public private(set) var thread: ChatThread?
    public private(set) var selection: Conversation.ID?
    public private(set) var busy: Set<Conversation.ID> = []
    public private(set) var gate: PrivacyGate
    public var query = "" {
        didSet { filter() }
    }
    public var sheet: Sheet? {
        didSet { if sheet != oldValue { clearSheetContent() } }
    }
    public var alert: ShellAlert?
    /// The message the composer answers.
    public var replyTarget: Message?

    // Content of the open sheet.
    public private(set) var address: InviteLink?
    public private(set) var invitation: InviteLink?
    public private(set) var offer: ConnectOffer?
    public private(set) var members: [GroupMember] = []
    public private(set) var isWorking = false
    public let isCoreLinked: Bool

    /// Text the user typed and has not sent, by conversation. Kept in memory only, until
    /// an explicit lock.
    @ObservationIgnored public var drafts: [Conversation.ID: String] = [:]

    private let backend: any ChatBackend
    private let authenticate: Authenticate
    private let waitForCore: @MainActor () async -> Void
    private var contentGeneration = 0
    /// Events that arrive while the list is being read. Nil when they can be applied at once.
    private var backlog: [ChatEvent]?
    private var isLoaded = false
    private var mustReadAgain = false
    private var isMarkingRead = false
    private var listener: Task<Void, Never>?

    public init(
        isCoreLinked: Bool,
        requiresAuthentication: Bool,
        backend: any ChatBackend,
        authenticate: @escaping Authenticate,
        waitForCore: @escaping @MainActor () async -> Void = {}
    ) {
        self.isCoreLinked = isCoreLinked
        gate = PrivacyGate(requiresAuthentication: requiresAuthentication)
        self.backend = backend
        self.authenticate = authenticate
        self.waitForCore = waitForCore
    }

    public var selected: Conversation? {
        conversations.first { $0.id == selection }
    }

    public var contacts: [Conversation] {
        conversations.filter {
            if case .contact = $0.ref { $0.status == .ready } else { false }
        }
    }

    // MARK: Privacy

    /// Changes the lock only after a successful check, so a device that cannot authenticate never
    /// locks its owner out.
    @discardableResult
    public func setRequiresAuthentication(_ required: Bool) -> Task<Void, Never> {
        Task {
            if await authenticate() { send(.requirementChanged(required)) }
        }
    }

    /// Covers and purges before returning. The task finishes any prompt or load that follows.
    @discardableResult
    public func send(_ event: PrivacyGate.Event) -> Task<Void, Never>? {
        let effects = gate.reduce(event)
        if effects.contains(.purgePlaintext) { purge() }
        if effects.contains(.discardDrafts) { drafts = [:] }
        if effects.contains(.authenticate) {
            return Task { await send(.authenticated(authenticate()))?.value }
        }
        if effects.contains(.load) {
            return Task { await load() }
        }
        if gate.showsContent { markOpenThreadRead() }
        return nil
    }

    /// Drops everything decrypted. `selection` is only a row ID, so the same chat reopens later.
    private func purge() {
        contentGeneration += 1
        isLoaded = false
        backlog = nil
        mustReadAgain = false
        isMarkingRead = false
        conversations = []
        thread = nil
        profile = nil
        query = ""
        sheet = nil
        alert = nil
        replyTarget = nil
        busy = []
        clearSheetContent()
        stage = .starting
    }

    private func clearSheetContent() {
        address = nil
        invitation = nil
        offer = nil
        members = []
        isWorking = false
    }

    // MARK: Loading

    public func retry() {
        stage = .starting
        Task { await load() }
    }

    private func load() async {
        do {
            // A purge while waiting means the core is stopping again, so it must not be started.
            try await current { await self.waitForCore() }
            let profile = try await current { try await self.backend.start() }
            listen()
            guard let profile else {
                stage = .needsProfile
                return
            }
            self.profile = profile
            try await readList()
        } catch is CancellationError {
        } catch {
            stage = .failed(Self.describe(error))
        }
    }

    public func refresh() async {
        guard isLoaded else { return }
        await perform("Could not refresh") { try await self.readList() }
    }

    /// Reads the list while holding back events, then replays them on the fresh copy. Replay is
    /// safe because items up to `lastItemID` are already counted.
    private func readList() async throws {
        guard backlog == nil else {
            mustReadAgain = true
            return
        }
        backlog = []
        do {
            repeat {
                mustReadAgain = false
                conversations = ChatList.sorted(
                    try await current { try await self.backend.conversations() })
            } while mustReadAgain
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            replayBacklog()
            throw error
        }
        isLoaded = true
        stage = .ready
        replayBacklog()
        if let selection {
            if selected == nil {
                select(nil)
            } else if thread?.id != selection {
                openThread(selection)
            }
        }
    }

    private func replayBacklog() {
        let held = backlog ?? []
        backlog = nil
        held.forEach(apply)
    }

    private func listen() {
        guard listener == nil else { return }
        listener = Task { [weak self, events = backend.events] in
            for await event in events { self?.receive(event) }
        }
    }

    // MARK: Events

    /// Drops events while the content is purged. The core has them on disk for the next load.
    func receive(_ event: ChatEvent) {
        if backlog != nil {
            backlog?.append(event)
        } else if isLoaded {
            apply(event)
        }
    }

    private func apply(_ event: ChatEvent) {
        switch event {
        case .newMessages(let entries):
            entries.forEach { apply($0) }
        case .updatedMessages(let entries):
            entries.forEach { apply($0) }
        case .removedMessages(let removals):
            apply(removals)
        case .conversation(let info, let replaced):
            upsert(info, replacing: replaced)
        case .stale(let ref):
            if thread?.id == ref.id { openThread(ref.id) }
            Task { await refresh() }
        case .suspended, .other:
            break
        }
    }

    private func apply(_ entry: ChatEntry) {
        var chat = upserted(entry.conversation)
        let isNew = entry.itemID > chat.lastItemID
        let isReading = isReading(chat.id)
        if isNew { chat.lastItemID = entry.itemID }
        if let message = entry.message {
            if isNew {
                if message.isUnread { chat.unread += 1 }
                chat.lastActivity = max(chat.lastActivity, message.sentAt)
            }
            if case .setting = message.body {
            } else if isNew || message.id == chat.preview?.id {
                chat.preview = message.replacing(chat.preview ?? message)
            }
            if thread?.id == chat.id,
                isNew || thread?.messages.contains(where: { $0.id == message.id }) == true
            {
                thread?.upsert(message)
            }
        }
        store(chat)
        if isReading { markOpenThreadRead() }
    }

    private func apply(_ removals: [MessageRemoval]) {
        var previewIsGone = false
        for removal in removals {
            switch removal {
            case .marked(let entry):
                apply(entry)
            case .gone(let ref, let id):
                if thread?.id == ref.id { thread?.messages.removeAll { $0.id == id } }
                if conversations.contains(where: { $0.id == ref.id && $0.preview?.id == id }) {
                    previewIsGone = true
                }
            }
        }
        if previewIsGone { Task { await refresh() } }
    }

    private func upserted(_ info: Conversation) -> Conversation {
        conversations.first { $0.id == info.id }?.updated(from: info) ?? info
    }

    private func upsert(_ info: Conversation, replacing replaced: ConversationRef? = nil) {
        store(upserted(info))
        guard let replaced, replaced != info.ref else { return }
        conversations.removeAll { $0.id == replaced.id }
        if selection == replaced.id { select(info.id) }
    }

    private func store(_ chat: Conversation) {
        var next = conversations.filter { $0.id != chat.id }
        next.append(chat)
        conversations = ChatList.sorted(next)
    }

    private func filter() {
        sections = ChatList.sections(conversations, matching: query)
    }

    // MARK: Thread

    public func select(_ id: Conversation.ID?) {
        guard id != selection else { return }
        selection = id
        thread = nil
        replyTarget = nil
        if let id { openThread(id) }
    }

    private func openThread(_ id: Conversation.ID) {
        guard isLoaded, let chat = conversations.first(where: { $0.id == id }) else { return }
        switch chat.ref {
        case .pending, .request: return
        case .contact, .group: break
        }
        if thread?.id != id { thread = ChatThread(id: id) }
        markOpenThreadRead()
        Task {
            await perform("Could not open the chat") {
                let page = try await self.current {
                    try await self.backend.page(of: chat.ref, before: nil)
                }
                guard self.thread?.id == id else { return }
                let known = Set(page.messages.map(\.id))
                let newest = page.messages.last?.id ?? 0
                let arrived = self.thread?.messages.filter {
                    $0.id > newest && !known.contains($0.id)
                }
                self.thread?.messages = page.messages + (arrived ?? [])
                self.thread?.cursor = page.cursor
                self.thread?.hasOlder = page.hasOlder
            }
            if thread?.id == id { thread?.isLoading = false }
        }
    }

    @discardableResult
    public func loadOlder() -> Task<Void, Never>? {
        guard let thread, thread.hasOlder, !thread.isLoading, let cursor = thread.cursor,
            let chat = conversations.first(where: { $0.id == thread.id })
        else { return nil }
        self.thread?.isLoading = true
        return Task {
            await perform("Could not load older messages") {
                let page = try await self.current {
                    try await self.backend.page(of: chat.ref, before: cursor)
                }
                guard self.thread?.id == chat.id, self.thread?.cursor == cursor else { return }
                self.thread?.messages.insert(contentsOf: page.messages, at: 0)
                self.thread?.cursor = page.cursor
                self.thread?.hasOlder = page.hasOlder
            }
            if self.thread?.id == chat.id { self.thread?.isLoading = false }
        }
    }

    private func isReading(_ id: Conversation.ID) -> Bool {
        gate.showsContent && selection == id
    }

    /// One command at a time. Messages that arrive meanwhile are picked up by another round.
    private func markOpenThreadRead() {
        guard let chat = selected, chat.unread > 0, isReading(chat.id), !isMarkingRead else {
            return
        }
        switch chat.ref {
        case .pending, .request: return
        case .contact, .group: break
        }
        isMarkingRead = true
        let seen = chat.unread
        let generation = contentGeneration
        Task {
            var succeeded = false
            await perform(nil) {
                try await self.current { try await self.backend.markRead(chat.ref) }
                succeeded = true
                if var read = self.conversations.first(where: { $0.id == chat.id }) {
                    read.unread = max(0, read.unread - seen)
                    self.store(read)
                }
            }
            guard generation == contentGeneration else { return }
            isMarkingRead = false
            if succeeded { markOpenThreadRead() }
        }
    }

    /// Returns false when the message was not sent, so the composer keeps its text.
    public func send(_ text: String) async -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let chat = selected, chat.canSend else { return false }
        let quoted = replyTarget?.id
        return await perform("Message not sent") {
            let entries = try await self.current {
                try await self.backend.send(text, to: chat.ref, quoting: quoted)
            }
            if self.replyTarget?.id == quoted { self.replyTarget = nil }
            entries.forEach { self.apply($0) }
        }
    }

    @discardableResult
    public func delete(_ message: Message, forEveryone: Bool) -> Task<Void, Never>? {
        guard let chat = selected else { return nil }
        return Task {
            await perform("Message not deleted") {
                let removals = try await self.current {
                    try await self.backend.delete(
                        [message.id], in: chat.ref, forEveryone: forEveryone)
                }
                self.apply(removals)
            }
        }
    }

    // MARK: Conversations

    /// Accepts a request or invitation, or retries a prepared chat.
    @discardableResult
    public func accept(_ chat: Conversation) -> Task<Void, Never> {
        act(on: chat, "Could not connect") {
            let accepted = try await self.current { try await self.backend.accept(chat) }
            self.upsert(accepted, replacing: chat.ref)
        }
    }

    /// Deletes a chat, leaves and deletes a group, or rejects a request.
    @discardableResult
    public func remove(_ chat: Conversation) -> Task<Void, Never> {
        act(on: chat, "Could not delete the chat") {
            try await self.current { try await self.backend.remove(chat) }
            self.conversations.removeAll { $0.id == chat.id }
            self.drafts[chat.id] = nil
            if self.selection == chat.id { self.select(nil) }
        }
    }

    private func act(
        on chat: Conversation, _ title: String, _ work: @escaping () async throws -> Void
    ) -> Task<Void, Never> {
        guard busy.insert(chat.id).inserted else { return Task {} }
        return Task {
            await perform(title, work)
            busy.remove(chat.id)
        }
    }

    // MARK: Profile, links, and groups

    /// Throws `ChatFailure`, which onboarding shows beside the field.
    public func createProfile(displayName: String, fullName: String) async throws {
        profile = try await current {
            try await self.backend.createProfile(displayName: displayName, fullName: fullName)
        }
        try await readList()
    }

    public func version() async -> String? { try? await backend.version() }

    public func loadAddress() async {
        await work("Could not read your address") {
            self.address = try await self.current { try await self.backend.address() }
        }
    }

    public func createAddress() async {
        await work("Could not create an address") {
            self.address = try await self.current { try await self.backend.createAddress() }
        }
    }

    /// The old address stops working at once, even if the new one cannot be created.
    public func replaceAddress() async {
        await work("Could not replace the address") {
            try await self.current { try await self.backend.deleteAddress() }
            self.address = nil
            self.address = try await self.current { try await self.backend.createAddress() }
        }
    }

    public func deleteAddress() async {
        await work("Could not delete the address") {
            try await self.current { try await self.backend.deleteAddress() }
            self.address = nil
        }
    }

    public func createInvitation() async {
        await work("Could not create a link") {
            let chat = try await self.current { try await self.backend.createInvitation() }
            self.upsert(chat)
            if case .invite(let link) = chat.status { self.invitation = link }
        }
    }

    /// Finds out what a pasted or scanned link leads to. Tells the other side nothing.
    public func lookUp(_ text: String) async {
        offer = nil
        await work("Could not open the link") {
            guard let link = ConnectLink(text) else { throw ChatFailure.invalidLink }
            self.offer = try await self.current { try await self.backend.offer(for: link) }
        }
    }

    public func discardOffer() { offer = nil }

    /// Connects and opens the chat. A failed start can leave a prepared chat to retry from.
    public func connect() async {
        guard let offer else { return }
        let succeeded = await work("Could not connect") {
            let chat = try await self.current { try await self.backend.connect(offer) }
            self.upsert(chat)
            self.sheet = nil
            self.select(chat.id)
        }
        if !succeeded { await refresh() }
    }

    public func createGroup(name: String, inviting contacts: Set<Conversation.ID>) async {
        await work("Could not create the group") {
            let group = try await self.current { try await self.backend.createGroup(name: name) }
            self.upsert(group)
            if case .group(let id) = group.ref { try await self.sendInvites(contacts, to: id) }
            self.sheet = nil
            self.select(group.id)
        }
    }

    public func loadMembers(of group: Int64) async {
        await work("Could not read the members") {
            self.members = try await self.current { try await self.backend.members(of: group) }
        }
    }

    public func invite(_ contacts: Set<Conversation.ID>, to group: Int64) async {
        await work("Could not invite") {
            try await self.sendInvites(contacts, to: group)
            self.members = try await self.current { try await self.backend.members(of: group) }
        }
    }

    /// One contact that cannot be invited does not stop the others.
    private func sendInvites(_ ids: Set<Conversation.ID>, to group: Int64) async throws {
        var failed: [String] = []
        for contact in contacts where ids.contains(contact.id) {
            guard case .contact(let id) = contact.ref else { continue }
            do {
                try await current { try await self.backend.invite(contact: id, to: group) }
            } catch is ChatFailure {
                failed.append(contact.name)
            }
        }
        if !failed.isEmpty {
            alert = ShellAlert(
                title: "Not everyone was invited",
                message: "Try again later: \(failed.formatted()).")
        }
    }

    @discardableResult
    public func leave(_ chat: Conversation) -> Task<Void, Never>? {
        guard case .group(let id) = chat.ref else { return nil }
        return act(on: chat, "Could not leave the group") {
            try await self.current { try await self.backend.leave(group: id) }
            await self.refresh()
        }
    }

    // MARK: Work

    /// `perform` for a sheet, one operation at a time.
    @discardableResult
    private func work(_ title: String, _ operation: () async throws -> Void) async -> Bool {
        guard !isWorking else { return false }
        let generation = contentGeneration
        isWorking = true
        let succeeded = await perform(title, operation)
        if generation == contentGeneration { isWorking = false }
        return succeeded
    }

    /// Runs `work` and throws `CancellationError` when the content was purged meanwhile, so a late
    /// answer never puts plaintext back.
    private func current<Value: Sendable>(
        _ work: @escaping () async throws -> Value
    ) async throws -> Value {
        let generation = contentGeneration
        let result: Result<Value, any Error>
        do {
            result = .success(try await work())
        } catch {
            result = .failure(error)
        }
        guard generation == contentGeneration else { throw CancellationError() }
        return try result.get()
    }

    /// Reports failures under `title`. Nil keeps them quiet.
    @discardableResult
    private func perform(_ title: String?, _ work: () async throws -> Void) async -> Bool {
        do {
            try await work()
            return true
        } catch is CancellationError {
            return false
        } catch {
            if let title { alert = ShellAlert(title: title, message: Self.describe(error)) }
            return false
        }
    }

    public static func describe(_ error: any Error) -> String {
        (error as? ChatFailure)?.message ?? (error as? any LocalizedError)?.errorDescription
            ?? "Something went wrong (\(type(of: error)))."
    }
}
