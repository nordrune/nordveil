// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// The running core as this package sees it: text in, JSON out.
public protocol CoreLink: ImportLink {
    var events: AsyncStream<CoreEvent> { get }
    /// Opens the database once. Later calls return the same paths, and repeat a failed reopen.
    func open() async throws -> CorePaths
    /// Releases the database files until `reopenStore`, whatever state the core is in.
    func closeStore() async throws
    /// Throws and leaves the store alone when `isWanted` says no right before the opening.
    func reopenStore(if isWanted: @Sendable () -> Bool) async throws
    func exchange(_ command: String) async throws -> Data

    /// An empty place for one backup, with every folder the core reads for it.
    func prepareArchive() async throws -> URL
    func removeArchive() async
    /// Only for showing it to the owner beside a backup, or for sending both to the new iPhone.
    func databasePassphrase() async throws -> String
    /// Whether the store may live on another iPhone by now. Works before the store is open.
    func isMoveUnconfirmed() async throws -> Bool
    /// Returns when it is on the disk.
    func setMoveUnconfirmed(_ isUnconfirmed: Bool) async throws
    /// Closes the store and deletes it with its passphrase and every temporary file. The next `open`
    /// makes a new one.
    func eraseStore() async throws

    /// Encrypts into the core's folder, under `name` or the next free one.
    func storeFile(_ data: Data, name: String) async throws -> FileSource
    /// The same for a file outside the app. Nothing decrypted is written on the way.
    func storeFile(
        from url: URL, name: String, limit: Int64
    ) async throws -> (source: FileSource, size: Int64)
    func reserveCapture(name: String) async throws -> URL
    func removeCapture(_ file: URL) async
    func removeFile(_ source: FileSource) async
    /// Decrypts into memory only.
    func readFile(_ source: FileSource) async throws -> Data
    /// Decrypts into a protected temporary file.
    func exportFile(_ source: FileSource, name: String) async throws -> URL
    func removeExport(_ file: URL) async
    /// Without `keepsCaptures`, the captures and what the system's pickers left as well.
    func removeExports(keepsCaptures: Bool) async
    func hasFiles(_ sources: [FileSource]) async throws -> Bool
    func fileUsage() async throws -> FileUsage
    func removeAllFiles() async throws
    func resizeImage(_ data: Data, limit: Int32) async throws -> Data
    func imageURI(_ data: Data, limit: Int32) async throws -> String
}

/// `ChatBackend` on the real core. Holds the user ID and nothing else.
public actor ChatClient: ChatBackend {
    static let pageSize = 60
    /// Sizes of upstream's apps: the photo, and the picture inside the message.
    static let photoBytes: Int32 = 261_120
    static let previewCharacters: Int32 = 14_000
    /// Upstream's app gives sends and receipts the same time to finish.
    static let suspendGraceMicroseconds = 15_000_000

    public nonisolated let events: AsyncStream<CoreEvent>
    let link: any CoreLink
    private var userID: Int64?
    private var isConfigured = false
    private var isNetworkRestored = false
    /// What the core has to assume for the network until the user saves other settings.
    private var networkFallback: JSONValue?
    private var lastEdits: [Record: Task<Void, Never>] = [:]
    /// The core is started. A stopped core must not be suspended, or it never starts again.
    private var isRunning = false
    private var starting: Task<Void, any Error>?
    private var exporting: Task<ArchiveExport, any Error>?
    private var importing: Task<Int, any Error>?
    private var mustActivate = false
    /// The chats are on their way to another iPhone. Nothing may start the core.
    private var isMoving = false
    /// From the way to the background until the app is back. An import that ends meanwhile must not
    /// open a database again.
    private var isLeaving = false

    public init(link: any CoreLink) {
        self.link = link
        events = link.events
    }

    // MARK: Lifecycle

    public func start() async throws -> ChatProfile? {
        try await requireStore()
        try await configure()
        try await activateIfNeeded()
        do {
            let profile = try await ask(.showActiveUser, ActiveUserReply.self).profile
            try await activateUser(profile)
            return profile
        } catch ChatFailure.noActiveUser {
            return nil
        }
    }

    private func requireStore() async throws {
        let isUnconfirmed = try await link.isMoveUnconfirmed()
        guard !isMoving, !isUnconfirmed else { throw ChatFailure.moveUnconfirmed }
    }

    private func configure() async throws {
        let paths = try await link.open()
        guard !isConfigured else { return }
        // The core wants both of these before it starts.
        try await run(.setFilePaths(paths))
        try await run(.encryptLocalFiles)
        isConfigured = true
    }

    /// Also the first command after `eraseStoreAfterMove`, so it may have to open a new store.
    public func createProfile(displayName: String, fullName: String) async throws -> ChatProfile {
        try await requireStore()
        try await configure()
        let command = WireCommand.createUser(displayName: displayName, fullName: fullName)
        let profile = try await ask(command, ActiveUserReply.self).profile
        try await activateUser(profile)
        return profile
    }

    public func switchProfile(to id: Int64) async throws -> ChatProfile {
        let profile = try await ask(.activateUser(id), ActiveUserReply.self).profile
        userID = profile.userID
        return profile
    }

    /// After the last one the core stops, so the next profile starts it like the first did.
    public func deleteProfile(_ id: Int64) async throws {
        try await run(.deleteUser(id))
        guard id == userID else { return }
        userID = nil
        isRunning = false
        try await run(.stop)
    }

    /// The ID is kept only after the start, because a core that never started reports no suspension.
    private func activateUser(_ profile: ChatProfile) async throws {
        // The core refuses to export while it runs, so a start in between would break the backup.
        _ = try? await exporting?.value
        guard !isMoving else { throw ChatFailure.moveUnconfirmed }
        let start = Task {
            try await restoreNetwork()
            try await run(.start)
            isRunning = true
            userID = profile.userID
        }
        starting = start
        defer { starting = nil }
        try await start.value
        try await activateIfNeeded()
    }

    /// Applies the saved network settings, or upstream's app defaults, before anything connects. A failure stops the start,
    /// because connecting without the user's proxy would show their IP address.
    private func restoreNetwork() async throws {
        guard !isNetworkRestored else { return }
        let current = try await ask(.network, NetworkReply.self).networkConfig
        var fallback = NetworkConfig(raw: current)
        fallback.reset()
        networkFallback = fallback.raw
        guard let saved = try await appSettings()["networkConfig"] else {
            throw ChatFailure.unreadableReply
        }
        if saved != current { try await run(.setNetwork(saved)) }
        isNetworkRestored = true
    }

    /// Everything that is saved, with our defaults where nothing is.
    private func appSettings() async throws -> JSONValue {
        var defaults = PrivacyOptions.defaults
        defaults["networkConfig"] = networkFallback
        return try await ask(.appSettings(default: .object(defaults)), AppSettingsReply.self)
            .appSettings
    }

    /// The records that the core replaces as a whole.
    enum Record: Hashable {
        case appSettings
        case profile(Int64)
        case group(Int64)
    }

    /// Runs an edit, which reads a record and sends it back, after the ones before it. Otherwise one
    /// could undo the other.
    func inTurn<Value: Sendable>(
        _ record: Record, _ edit: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        let previous = lastEdits[record]
        let next = Task {
            await previous?.value
            return try await edit()
        }
        lastEdits[record] = Task { _ = await next.result }
        return try await next.value
    }

    /// Changes some fields and keeps the others. Without our network defaults, saving would fix the
    /// core's own ones, which never route privately.
    func editAppSettings(_ change: @escaping @Sendable (inout JSONValue) -> Void) async throws {
        guard networkFallback != nil else { throw ChatFailure.noActiveUser }
        try await inTurn(.appSettings) {
            var settings = try await self.appSettings()
            change(&settings)
            try await self.run(.saveAppSettings(settings))
        }
    }

    public func privacy() async throws -> PrivacyOptions {
        PrivacyOptions(settings: try await appSettings())
    }

    public func callSettings() async throws -> CallSettings {
        CallSettings(settings: try await appSettings())
    }

    /// Stops the core for the export, and starts it again whatever happens. Suspending waits for
    /// this. If iOS closes the database first, the next `start` finds a stopped core and starts it.
    public func exportArchive() async throws -> ArchiveExport {
        guard !isMoving else { throw ChatFailure.notPossibleNow }
        if let exporting { return try await exporting.value }
        return try await export(restarts: true)
    }

    private func export(restarts: Bool) async throws -> ArchiveExport {
        let export = Task {
            let file = try await link.prepareArchive()
            let passphrase = try await link.databasePassphrase()
            isRunning = false
            let result: Result<ArchiveReply, any Error>
            do {
                try await run(.stop)
                let command = WireCommand.exportArchive(path: file.path(percentEncoded: false))
                result = .success(try await ask(command, ArchiveReply.self))
            } catch {
                result = .failure(error)
            }
            do {
                if restarts || (try? result.get()) == nil {
                    try await run(.start)
                    isRunning = true
                }
                let skipped = try result.get().archiveErrors.count
                return ArchiveExport(file: file, passphrase: passphrase, skippedFiles: skipped)
            } catch {
                await link.removeArchive()
                throw error
            }
        }
        exporting = export
        defer { exporting = nil }
        return try await export.value
    }

    public func removeArchive() async { await link.removeArchive() }

    // MARK: Moving to another iPhone

    /// The core sends and receives nothing from here on, because a message that only this iPhone gets
    /// would put the new one out of step.
    public func prepareMoveExport() async throws -> ArchiveExport {
        guard !isMoving, exporting == nil, importing == nil else {
            throw ChatFailure.notPossibleNow
        }
        isMoving = true
        do {
            try? await starting?.value
            return try await export(restarts: false)
        } catch {
            isMoving = false
            throw error
        }
    }

    public func sealMove() async throws {
        guard isMoving else { throw ChatFailure.notPossibleNow }
        try await link.setMoveUnconfirmed(true)
        await link.removeArchive()
    }

    /// Does nothing without a move. While the app is leaving, the next `start` starts the core.
    public func cancelMoveExport() async throws {
        let isUnconfirmed = try await link.isMoveUnconfirmed()
        guard isMoving || isUnconfirmed else { return }
        await link.removeArchive()
        try await link.setMoveUnconfirmed(false)
        isMoving = false
        guard !isLeaving, !isRunning, userID != nil else { return }
        let start = Task {
            try await run(.start)
            isRunning = true
        }
        starting = start
        defer { starting = nil }
        try await start.value
    }

    public func eraseStoreAfterMove() async throws {
        let isUnconfirmed = try await link.isMoveUnconfirmed()
        guard isMoving || isUnconfirmed else { throw ChatFailure.notPossibleNow }
        // Stays after a failure, when the note may be gone with half of the store.
        isMoving = true
        // Its core may be gone even when something else fails.
        forgetStore()
        try await link.eraseStore()
        isMoving = false
    }

    /// The store rests while the backup is put together and checked beside it, so nothing changes in
    /// it until then. Leaving the app gives up.
    public func importArchive(from url: URL, passphrase: String) async throws -> Int {
        guard importing == nil, !isMoving else { throw ChatFailure.notPossibleNow }
        let task = Task { try await replaceStore(from: url, passphrase: passphrase) }
        importing = task
        defer { importing = nil }
        return try await task.value
    }

    private func replaceStore(from url: URL, passphrase: String) async throws -> Int {
        let phrase = passphrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phrase.isEmpty else { throw ChatFailure.wrongPassphrase }
        var isNewSession = false
        do {
            let place = try await link.prepareImport(from: url)
            try? await starting?.value
            _ = try? await exporting?.value
            try Task.checkCancellation()
            if isRunning {
                mustActivate = true
                try? await run(.suspend(microseconds: 0))
            }
            try await link.closeStore()
            let skipped = try await ArchiveImport(link: link, passphrase: phrase).run(in: place)
            try Task.checkCancellation()
            isNewSession = true
            forgetStore()
            try await link.commitImport()
            if isLeaving { await closeStore() }
            return skipped
        } catch {
            await link.discardImport()
            if !isLeaving {
                // The old core may be the one that sleeps, or a new one that has to start.
                if isNewSession { mustActivate = true }
                try? await resume()
                if isNewSession { _ = try? await start() }
                if isLeaving { await closeStore() }
            }
            throw error
        }
    }

    /// Nothing that was set up in the old core holds for the next one.
    private func forgetStore() {
        userID = nil
        isConfigured = false
        isNetworkRestored = false
        networkFallback = nil
        lastEdits = [:]
        isRunning = false
        mustActivate = false
    }

    /// True when the core accepted the command and will report `.suspended`.
    public func suspend() async -> Bool {
        isLeaving = true
        if let importing {
            importing.cancel()
            _ = await importing.result
            // It may have put the core to sleep already, and a second time reports nothing.
            if mustActivate { return false }
        }
        // A start that loses its database halfway leaves the core running without connections.
        try? await starting?.value
        _ = try? await exporting?.value
        guard isRunning else { return false }
        do {
            try await run(.suspend(microseconds: Self.suspendGraceMicroseconds))
            return true
        } catch {
            return false
        }
    }

    /// Stops at once and closes the database. The core reports no `.suspended` for this.
    public func stopNow() async {
        isLeaving = true
        importing?.cancel()
        if starting != nil { mustActivate = true }
        if isRunning { try? await run(.suspend(microseconds: 0)) }
        await closeStore()
        _ = await importing?.result
    }

    /// The link reports a failure. Nothing better can be done on the way to the background.
    public func closeStore() async {
        try? await link.closeStore()
    }

    /// Opens the database, then wakes the core. After a failure, `start` tries both again.
    /// `isWanted` is asked again at every step, because a `stopNow` can overtake each of them.
    public func resume(if isWanted: @Sendable () -> Bool = { true }) async throws {
        guard isWanted() else { throw CancellationError() }
        isLeaving = false
        if isRunning { mustActivate = true }
        try await link.reopenStore(if: isWanted)
        guard isWanted() else { throw CancellationError() }
        try await activateIfNeeded()
    }

    /// Does nothing before a profile exists or while the core is stopped, because it refuses then.
    private func activateIfNeeded() async throws {
        guard mustActivate, isRunning, userID != nil else { return }
        try await run(.activate)
        mustActivate = false
    }

    public func version() async throws -> VersionInfo {
        try await ask(.version, VersionReply.self).versionInfo
    }

    /// Never while the chats are being moved or copied, because a command could start the core then.
    public func runRawCommand(_ command: String) async throws -> String {
        try await requireStore()
        guard exporting == nil, importing == nil else { throw ChatFailure.notPossibleNow }
        let reply = try await link.exchange(command)
        // A core that was stopped here must not be suspended later. See `isRunning`.
        if (try? WireReply.decode(StoppedReply.self, from: reply)) != nil {
            isRunning = false
        } else if (try? WireReply.decode(StartedReply.self, from: reply)) != nil {
            isRunning = true
        }
        return String(decoding: reply, as: UTF8.self)
    }

    // MARK: Chats

    public func conversations() async throws -> [Conversation] {
        try await ask(.chats(user: user()), ChatsReply.self).conversations
    }

    public func page(
        of ref: ConversationRef, before cursor: Int64?, matching text: String?
    ) async throws -> MessagePage {
        let command = WireCommand.chat(
            ref, before: cursor, count: Self.pageSize, matching: text)
        let chat = try await ask(command, ChatReply.self).chat
        guard let conversation = chat.conversation else { throw ChatFailure.notFound }
        return MessagePage(
            conversation: conversation,
            messages: chat.items.compactMap(\.message),
            cursor: chat.items.first?.id,
            hasOlder: chat.items.count >= Self.pageSize
        )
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

    public func clear(_ ref: ConversationRef) async throws { try await run(.clearChat(ref)) }

    public func set(_ settings: ChatSettings, for ref: ConversationRef) async throws {
        try await run(.setChatSettings(ref, settings.raw))
    }

    public func accept(
        _ conversation: Conversation, incognito: Bool
    ) async throws -> Conversation {
        switch (conversation.status, conversation.ref) {
        case (.request(.contact(let request)), _):
            return try await contact(.acceptContact(request: request, incognito: incognito))
        case (.request(.member), .contact(let id)):
            return try await contact(.acceptMemberContact(id))
        case (.request(.group), .group(let id)):
            return try await ask(.joinGroup(id), GroupReply.self).groupInfo.conversation
        case (.unsentInvite, .contact(let id)):
            return try await contact(.inviteMemberContact(id))
        case (.prepared, .contact):
            return try await contact(.connectPrepared(conversation.ref, incognito: incognito))
        case (.prepared, .group):
            let command = WireCommand.connectPrepared(conversation.ref, incognito: incognito)
            return try await ask(command, GroupReply.self).groupInfo.conversation
        default:
            return conversation
        }
    }

    // MARK: Links

    public func createInvitation(incognito: Bool) async throws -> Conversation {
        let command = WireCommand.createInvitation(user: try user(), incognito: incognito)
        return try await ask(command, InvitationReply.self).connection.conversation
    }

    public func setIncognito(_ incognito: Bool, connection: Int64) async throws -> Conversation {
        let command = WireCommand.setConnectionIncognito(
            connection: connection, incognito: incognito)
        return try await ask(command, ConnectionReply.self).toConnection.conversation
    }

    public func offer(for link: ConnectLink) async throws -> ConnectOffer {
        try await ask(.plan(user: user(), link), PlanReply.self).offer.get()
    }

    public func connect(_ offer: ConnectOffer, incognito: Bool) async throws -> Conversation {
        let user = try user()
        switch offer.step {
        case .open(let conversation):
            return conversation
        case .reconnect(let id):
            return try await contact(
                .reconnect(user: user, contact: id, incognito: incognito))
        case .connect(let link):
            let command = WireCommand.connect(user: user, link, incognito: incognito)
            let reply = try await ask(command, ConnectReply.self)
            guard let chat = reply.connection?.conversation ?? reply.contact?.conversation else {
                throw ChatFailure.unreadableReply
            }
            return chat
        case .prepareContact(let link, let data):
            return try await startPrepared(
                .prepareContact(user: user, link, data), incognito: incognito)
        case .prepareGroup(let link, let data, let direct):
            return try await startPrepared(
                .prepareGroup(user: user, link, direct: direct, data), incognito: incognito)
        }
    }

    /// Upstream's two steps: the chat exists first, so a failed connection can be retried from it.
    private func startPrepared(
        _ command: WireCommand, incognito: Bool
    ) async throws -> Conversation {
        guard let chat = try await ask(command, ChatReply.self).chat.conversation else {
            throw ChatFailure.unreadableReply
        }
        return try await accept(chat, incognito: incognito)
    }

    // MARK: Transport

    func user() throws -> Int64 {
        guard let userID else { throw ChatFailure.noActiveUser }
        return userID
    }

    func contact(_ command: WireCommand) async throws -> Conversation {
        try await ask(command, ContactReply.self).contact.conversation
    }

    func run(_ command: WireCommand) async throws {
        _ = try await ask(command, DoneReply.self)
    }

    func ask<Body: WireBody>(
        _ command: WireCommand, _ body: Body.Type
    ) async throws -> Body {
        try WireReply.decode(body, from: await link.exchange(command.text))
    }
}
