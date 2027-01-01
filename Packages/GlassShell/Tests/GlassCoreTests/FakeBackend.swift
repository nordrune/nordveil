// SPDX-License-Identifier: AGPL-3.0-only
import Dispatch
import Foundation
import Observation

@testable import GlassCore

/// Lets a test stop one backend call halfway and decide when it goes on.
final class Hold: Sendable {
    private let arrival = AsyncStream<Void>.makeStream()
    private let departure = AsyncStream<Void>.makeStream()

    /// Goes on after a while when nothing arrives, so the test fails instead of hanging.
    func reached() async {
        arrival.continuation.finishAtDeadline()
        for await _ in arrival.stream { return }
    }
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
        case attach
        /// The name of the staged file.
        case discard(String)
        case removeExport
        case remove(String)
        case accept(String, incognito: Bool)
        case connect(incognito: Bool)
        case invite(Int64)
        case createGroup(incognito: Bool)
        case switchProfile(Int64)
        case deleteProfile(Int64)
        case exportArchive
        case removeArchive
        /// Anything else, named after its command.
        case change(String)
    }

    nonisolated let events: AsyncStream<CoreEvent>
    nonisolated let emit: AsyncStream<CoreEvent>.Continuation
    private(set) var calls: [Call] = []
    private var users: [ChatProfile]
    private var activeID: Int64?
    private var details = FakeBackend.friend
    private var list: [Conversation]
    private var pages: [Int64?: MessagePage] = [:]
    private var failures: [Call: ChatFailure] = [:]
    private var holds: [Call: Hold] = [:]
    private var sent: [ChatEntry] = []
    private var accepted: Conversation?
    private var updated: ChatEntry?
    fileprivate var archive = ArchiveExport(
        file: URL(filePath: "/tmp/backup.zip"), passphrase: "00ff")
    /// Real files, for tests that write into a capture.
    fileprivate var captures: TemporaryExports?
    /// Reads the backup before it is deleted with its file.
    fileprivate var restored: @Sendable (URL) -> Void = { _ in }
    fileprivate var skippedInImport = 0
    private(set) var approvals: [Bool] = []
    /// Where the files came from.
    private(set) var stagedURLs: [URL] = []
    /// The files of the messages, in the order they were sent.
    private(set) var sentFiles: [String] = []
    /// Whom sent and edited messages name.
    private(set) var sentMentions: [Mentions.Names] = []
    fileprivate var crew = [
        GroupMember(
            id: 3, name: "Bo", role: .member, contactID: nil, isCurrent: true, isInvited: false)
    ]
    enum Sweep { case exports, everything }
    /// What purges deleted.
    private(set) var sweeps: [Sweep] = []
    private var results: [String: MessagePage] = [:]
    fileprivate(set) var options = PrivacyOptions()
    fileprivate var labels: [ChatTag] = []
    fileprivate var isMissingFiles = false
    fileprivate var channelRelays: [ChannelRelay] = []
    fileprivate var ringing: [IncomingCall] = []
    fileprivate var callOptions = CallSettings()
    fileprivate(set) var callCommands: [(contact: Int64, command: CallCommand)] = []

    init(
        conversations: [Conversation] = [],
        profile: ChatProfile? = ChatProfile(userID: 1, displayName: "me")
    ) {
        (events, emit) = AsyncStream.makeStream()
        list = conversations
        users = profile.map { [$0] } ?? []
        activeID = profile?.userID
    }

    func hold(_ call: Call) -> Hold {
        let hold = Hold()
        holds[call] = hold
        return hold
    }

    /// Waits for a call that the model makes on its own. False when it never comes.
    func logged(_ call: Call) async -> Bool {
        for _ in 0..<5_000 where !calls.contains(call) {
            // sleep-ok: bounded poll for a call that may never come
            try? await Task.sleep(for: .milliseconds(1))
        }
        return calls.contains(call)
    }

    func fail(_ call: Call, with failure: ChatFailure?) { failures[call] = failure }
    func set(conversations: [Conversation]) { list = conversations }
    func set(page: MessagePage, before cursor: Int64? = nil) { pages[cursor] = page }
    func set(sent: [ChatEntry]) { self.sent = sent }
    /// The answer to edits, reactions, and file commands.
    func set(updated: ChatEntry?) { self.updated = updated }
    func set(accepted: Conversation) { self.accepted = accepted }
    func add(profile: ChatProfile) { users.append(profile) }
    func set(contact: ContactDetails) { details = contact }
    func set(results: MessagePage, for text: String) { self.results[text] = results }
    func set(options: PrivacyOptions) { self.options = options }
    func set(tags: [ChatTag]) { labels = tags }
    func set(archive: ArchiveExport) { self.archive = archive }
    func set(captures: TemporaryExports) { self.captures = captures }
    func skipInImport(_ count: Int) { skippedInImport = count }
    func onImport(_ read: @escaping @Sendable (URL) -> Void) { restored = read }
    func loseFiles() { isMissingFiles = true }
    func set(relays: [ChannelRelay]) { channelRelays = relays }

    private func record(_ call: Call) async throws {
        calls.append(call)
        if let hold = holds.removeValue(forKey: call) { await hold.pass() }
        if let failure = failures[call] { throw failure }
    }

    /// Reads can be held and refused like changes, but are not logged.
    private func read(_ name: String) async throws {
        let call = Call.change(name)
        if let hold = holds.removeValue(forKey: call) { await hold.pass() }
        if let failure = failures[call] { throw failure }
    }

    func start() async throws -> ChatProfile? {
        try await record(.start)
        return users.first { $0.userID == activeID }
    }

    func createProfile(displayName: String, fullName: String) async throws -> ChatProfile {
        guard displayName != "taken" else { throw ChatFailure.nameTaken }
        let id = (users.map(\.userID).max() ?? 0) + 1
        let created = ChatProfile(userID: id, displayName: displayName, fullName: fullName)
        users.append(created)
        activeID = id
        return created
    }

    func version() async throws -> VersionInfo { VersionInfo(core: "7.1.7.0") }
    func runRawCommand(_ command: String) async throws -> String {
        try await record(.change("raw \(command)"))
        return #"{"result":"\#(command)"}"#
    }

    func conversations() async throws -> [Conversation] {
        let snapshot = list
        try await record(.conversations)
        return snapshot
    }

    func page(
        of ref: ConversationRef, before cursor: Int64?, matching text: String?
    ) async throws -> MessagePage {
        if let text {
            let found = results[text]
            try await record(.change("search \(ref.id) \(text)"))
            return found
                ?? MessagePage(
                    conversation: Conversation(ref: ref, name: ""), messages: [], cursor: nil,
                    hasOlder: false)
        }
        try await record(.page(ref.id, cursor))
        return pages[cursor]
            ?? MessagePage(
                conversation: Conversation(ref: ref, name: ""), messages: [], cursor: nil,
                hasOlder: false)
    }

    func send(
        _ text: String, mentions: Mentions.Names, file: StagedFile?, to ref: ConversationRef,
        asGroup: Bool, quoting: Int64?
    ) async throws -> [ChatEntry] {
        sentMentions.append(mentions)
        if asGroup { calls.append(.change("as group")) }
        try await record(.send(text, ref.id, quoting))
        if let file { sentFiles.append(file.name) }
        return sent
    }
    func update(
        _ message: Message, in ref: ConversationRef, text: String, mentions: Mentions.Names
    ) async throws -> ChatEntry? {
        sentMentions.append(mentions)
        try await record(.change("update \(ref.id) \(message.id) \(text)"))
        return updated
    }
    func react(
        _ emoji: String, _ isOn: Bool, to id: Int64, in ref: ConversationRef
    ) async throws -> ChatEntry? {
        try await record(.change("react \(ref.id) \(id) \(emoji) \(isOn)"))
        return updated
    }
    func forward(
        _ ids: [Int64], from source: ConversationRef, to target: ConversationRef, asGroup: Bool
    ) async throws -> [ChatEntry] {
        if asGroup { calls.append(.change("as group")) }
        try await record(.change("forward \(ids) \(source.id) \(target.id)"))
        return sent
    }
    func info(of id: Int64, in ref: ConversationRef) async throws -> MessageInfo {
        try await read("info \(id)")
        return MessageInfo(message: GlassCoreTests.message(id))
    }
    func setUnread(_ isUnread: Bool, _ ref: ConversationRef) async throws {
        try await record(.change("unread \(ref.id) \(isUnread)"))
    }

    func stagePhoto(_ photo: CleanImage) async throws -> StagedFile {
        let isFullSize = photo.data == FakeImages.fullSize
        try await record(isFullSize ? .change("full size") : .attach)
        return staged(isFullSize ? "HD.jpg" : "IMG.jpg", photo: true)
    }
    func stageFile(at url: URL, name: String) async throws -> StagedFile {
        stagedURLs.append(url)
        try await record(.attach)
        return staged(name)
    }
    func reserveCapture(name: String) async throws -> URL {
        try await read("reserve")
        if let captures { return try await captures.reserve(name: name) }
        return URL(filePath: "/tmp/capture/\(name)")
    }
    func stageVoice(at file: URL, seconds: Int) async throws -> StagedFile {
        try await record(.change("voice \(seconds)"))
        return StagedFile(
            source: voiceSource("voice_1.m4a"), kind: .voice(seconds: seconds), size: 9)
    }
    func stageVideo(at file: URL, _ clip: VideoClip) async throws -> StagedFile {
        try await record(.change("video \(clip.seconds)"))
        return StagedFile(
            source: voiceSource("video_1.mp4"),
            kind: .video(preview: "data:image/jpg;base64,AAAA", seconds: clip.seconds), size: 9)
    }
    func removeCapture(_ file: URL) async {
        await captures?.remove(file)
        try? await record(.change("remove capture \(file.lastPathComponent)"))
    }
    func discard(_ file: StagedFile) async { try? await record(.discard(file.name)) }
    func receive(_ file: Int64, approvesServers: Bool) async throws -> ChatEntry {
        approvals.append(approvesServers)
        if !approvesServers { try await record(.change("receive \(file)")) }
        guard let updated else { throw ChatFailure.fileGone }
        return updated
    }
    func cancel(_ file: Int64) async throws -> ChatEntry? {
        try await record(.change("cancel \(file)"))
        return updated
    }
    func contents(of source: FileSource) async throws -> Data {
        try await read("contents")
        return Data(source.filePath.utf8)
    }
    func export(_ source: FileSource, name: String) async throws -> URL {
        try await read("export")
        return URL(filePath: "/tmp/\(name)")
    }
    func removeExport(_ file: URL) async { try? await record(.removeExport) }
    func removeExports(keepsCaptures: Bool) async {
        sweeps.append(keepsCaptures ? .exports : .everything)
    }
    func hasFiles(_ sources: [FileSource]) async throws -> Bool { !isMissingFiles }
    func fileUsage() async throws -> FileUsage {
        isMissingFiles ? FileUsage(count: 0, bytes: 0) : FileUsage(count: 2, bytes: 2_000)
    }
    func removeAllFiles() async throws {
        try await record(.change("remove files"))
        isMissingFiles = true
    }

    func delete(
        _ ids: [Int64], in ref: ConversationRef, forEveryone: Bool
    ) async throws
        -> [MessageRemoval]
    {
        calls.append(.change("delete \(ids) \(forEveryone)"))
        return ids.map { .gone(ref, id: $0) }
    }

    func markRead(_ ref: ConversationRef) async throws { try await record(.markRead(ref.id)) }

    func remove(_ conversation: Conversation) async throws {
        try await record(.remove(conversation.id))
        list.removeAll { $0.id == conversation.id }
    }

    func clear(_ ref: ConversationRef) async throws { try await record(.change("clear \(ref.id)")) }
    func set(_ settings: ChatSettings, for ref: ConversationRef) async throws {
        try await record(.change("settings \(ref.id) \(settings.alerts)"))
    }

    func accept(_ conversation: Conversation, incognito: Bool) async throws -> Conversation {
        try await record(.accept(conversation.id, incognito: incognito))
        return accepted ?? conversation
    }

    func createInvitation(incognito: Bool) async throws -> Conversation {
        try await read("invitation")
        return invite(incognito: incognito)
    }
    func setIncognito(_ incognito: Bool, connection: Int64) async throws -> Conversation {
        try await record(.change("incognito \(connection) \(incognito)"))
        return invite(incognito: incognito)
    }
    private func invite(incognito: Bool) -> Conversation {
        Conversation(
            ref: .pending(9), name: "Invite link",
            status: .invite(InviteLink(full: "f", short: "s")), isIncognito: incognito)
    }
    func offer(for link: ConnectLink) async throws -> ConnectOffer {
        try await read("offer")
        return ConnectOffer(title: "Ann", step: .open(GlassCoreTests.conversation(1)))
    }
    func connect(_ offer: ConnectOffer, incognito: Bool) async throws -> Conversation {
        try await record(.connect(incognito: incognito))
        return accepted ?? GlassCoreTests.conversation(1)
    }
}

extension FakeBackend {
    func profiles() async throws -> [ChatProfile] {
        try await read("profiles")
        return users
    }
    func switchProfile(to id: Int64) async throws -> ChatProfile {
        try await record(.switchProfile(id))
        guard let next = users.first(where: { $0.userID == id }) else { throw ChatFailure.notFound }
        activeID = id
        return next
    }
    func deleteProfile(_ id: Int64) async throws {
        try await record(.deleteProfile(id))
        if id == activeID, users.count > 1 { throw ChatFailure.other("cantDeleteActiveUser") }
        users.removeAll { $0.userID == id }
        if id == activeID { activeID = nil }
    }
    func muteProfile(_ id: Int64, _ isMuted: Bool) async throws {
        try await record(.change("mute \(id) \(isMuted)"))
    }
    func rename(_ names: ProfileNames) async throws {
        try await record(.change("rename"))
        users = users.map {
            $0.userID == activeID
                ? ChatProfile(userID: $0.userID, displayName: names.displayName, bio: names.bio)
                : $0
        }
    }
    func set(_ preferences: ChatPreferences) async throws {
        try await record(.change("preferences"))
    }
    func set(_ option: ChatProfile.Option, _ isOn: Bool) async throws {
        try await record(.change("\(option) \(isOn)"))
    }

    func profileImage(from data: Data) async throws -> ProfileImage {
        try await read("image")
        return ProfileImage("data:image/jpg;base64,\(data.base64EncodedString())")!
    }
    func set(_ image: ProfileImage?) async throws {
        try await record(.change("image \(image == nil ? "none" : "new")"))
        users = users.map {
            $0.userID == activeID
                ? ChatProfile(userID: $0.userID, displayName: $0.displayName, image: image) : $0
        }
    }

    private static let address = ContactAddress(
        link: InviteLink(full: "f", short: "s"), settings: AddressSettings(), allowsIncognito: false
    )

    func address() async throws -> ContactAddress? { nil }
    func createAddress() async throws -> ContactAddress {
        try await record(.change("create address"))
        return Self.address
    }
    func deleteAddress() async throws { try await record(.change("delete address")) }
    func set(_ settings: AddressSettings) async throws -> ContactAddress {
        ContactAddress(link: Self.address.link, settings: settings, allowsIncognito: false)
    }
    func rotateAddressKeys() async throws -> ContactAddress { Self.address }

    func exportArchive() async throws -> ArchiveExport {
        try await record(.exportArchive)
        return ArchiveExport(file: URL(filePath: "/tmp/backup.zip"), passphrase: "00ff")
    }
    func removeArchive() async { try? await record(.removeArchive) }
    func prepareMoveExport() async throws -> ArchiveExport {
        try await record(.change("move export"))
        return archive
    }
    func sealMove() async throws { try await record(.change("move seal")) }
    func cancelMoveExport() async throws { try await record(.change("move cancel")) }
    func eraseStoreAfterMove() async throws {
        try await record(.change("move erase"))
        users = []
        list = []
        activeID = nil
    }
    func importArchive(from url: URL, passphrase: String) async throws -> Int {
        try await record(.change("import \(passphrase)"))
        restored(url)
        if users.isEmpty {
            users = [ChatProfile(userID: 1, displayName: "me")]
            activeID = 1
        }
        return skippedInImport
    }
}

extension FakeBackend {
    static let friend = ContactDetails(name: "Ann", identity: .profile("me"))

    func contact(_ id: Int64) async throws -> ContactDetails {
        try await read("contact \(id)")
        return details
    }
    func setAlias(_ alias: String, contact: Int64) async throws -> Conversation {
        GlassCoreTests.conversation(contact, alias)
    }
    func set(_ preferences: ChatPreferences, contact: Int64) async throws {
        try await record(.change("preferences @\(contact)"))
    }
    func securityCode(contact: Int64) async throws -> SecurityCode { SecurityCode("11 22") }
    func verify(_ code: SecurityCode?, contact: Int64) async throws -> Bool {
        try await record(.change("verify \(code?.text ?? "")"))
        return code?.text == "11 22"
    }
    func switchServer(contact: Int64) async throws { try await record(.change("switch")) }
    func syncEncryption(contact: Int64, force: Bool) async throws {
        try await record(.change("sync \(force)"))
    }
}

extension FakeBackend {
    private static let owned = GroupAccess(
        role: .owner, mustLeaveBeforeDelete: false, memberCount: 2)

    func createGroup(name: String, incognito: Bool) async throws -> Conversation {
        try await record(.createGroup(incognito: incognito))
        return Conversation(ref: .group(5), name: name)
    }
    func group(_ id: Int64) async throws -> GroupDetails {
        GroupDetails(
            names: ProfileNames(displayName: "Crew"), identity: .profile("me"), access: Self.owned)
    }
    func members(of group: Int64) async throws -> [GroupMember] {
        try await read("members")
        return crew
    }
    func set(members: [GroupMember]) { crew = members }
    func invite(contact: Int64, to group: Int64) async throws { try await record(.invite(contact)) }
    func leave(group: Int64) async throws {}
    func rename(group: Int64, _ names: ProfileNames) async throws -> Conversation {
        Conversation(ref: .group(group), name: names.displayName)
    }
    func set(_ preferences: GroupPreferences, group: Int64) async throws {}
    func set(_ image: ProfileImage?, group: Int64) async throws -> Conversation {
        try await record(.change("group image \(image == nil ? "none" : "new")"))
        return Conversation(ref: .group(group), name: "Crew", image: image)
    }
    func createChannel(name: String) async throws -> NewChannel {
        try await record(.change("channel \(name)"))
        return NewChannel(
            conversation: Conversation(ref: .group(8), name: name), link: Self.link(.observer),
            relays: [ChannelRelay(id: 1, name: "R", state: .connecting)])
    }
    func relays(of channel: Int64) async throws -> [ChannelRelay] {
        try await read("relays")
        return channelRelays
    }

    private static func link(_ role: GroupRole) -> GroupLink {
        GroupLink(link: InviteLink(full: "f", short: "s"), role: role)
    }

    func link(of group: Int64) async throws -> GroupLink? { nil }
    func createLink(for group: Int64, role: GroupRole) async throws -> GroupLink { Self.link(role) }
    func setLinkRole(_ role: GroupRole, group: Int64) async throws -> GroupLink { Self.link(role) }
    func deleteLink(of group: Int64) async throws {}
    func setRole(_ role: GroupRole, member: Int64, group: Int64) async throws {
        try await record(.change("role \(member) \(role)"))
    }
    func block(_ isBlocked: Bool, member: Int64, group: Int64) async throws {
        try await record(.change("block \(member) \(isBlocked)"))
    }
    func remove(member: Int64, group: Int64, withMessages: Bool) async throws {
        try await record(.change("remove \(member)\(withMessages ? " with messages" : "")"))
    }
    func message(member: Int64, group: Int64) async throws -> Conversation {
        GlassCoreTests.conversation(7, "Bo")
    }
}

extension FakeBackend {
    func network() async throws -> NetworkConfig { NetworkConfig() }
    func set(_ network: NetworkConfig) async throws { try await record(.change("network")) }
    func reconnect() async throws { try await record(.change("reconnect")) }
    func operators() async throws -> [ServerOperator] { [] }
    func set(_ operators: [ServerOperator]) async throws {}
    func servers() async throws -> ServerList { ServerList() }
    func set(_ servers: ServerList) async throws { try await record(.change("servers")) }
    func test(_ server: ServerAddress) async throws -> ServerTest { .passed }
}

extension FakeBackend {
    func subscriptions() async throws -> Subscriptions {
        try await read("subscriptions")
        return Subscriptions(active: 3, pending: 1, hasSession: true)
    }
    func serverStats() async throws -> ServerStats { throw ChatFailure.unreadableReply }
    func resetServerStats() async throws { try await record(.change("reset stats")) }

    func privacy() async throws -> PrivacyOptions {
        try await read("privacy")
        return options
    }
    func set(_ privacy: PrivacyOptions) async throws {
        try await record(.change("privacy"))
        options = privacy
    }
    func retention() async throws -> Int { 0 }
    func setRetention(_ seconds: Int) async throws {
        try await record(.change("retention \(seconds)"))
    }
    func setRetention(_ seconds: Int?, for ref: ConversationRef) async throws {
        try await record(.change("retention \(ref.id) \(seconds.map(String.init) ?? "default")"))
    }

    func tags() async throws -> [ChatTag] {
        try await read("tags")
        return labels
    }
    func createTag(_ draft: ChatTag.Draft) async throws -> [ChatTag] {
        try await record(.change("create tag \(draft.text)"))
        labels.append(ChatTag(id: 9, emoji: draft.emoji, text: draft.text))
        return labels
    }
    func updateTag(_ id: ChatTag.ID, _ draft: ChatTag.Draft) async throws {
        try await record(.change("update tag \(id) \(draft.text)"))
    }
    func deleteTag(_ id: ChatTag.ID) async throws { try await record(.change("delete tag \(id)")) }
    func reorderTags(_ ids: [ChatTag.ID]) async throws {
        try await record(.change("reorder \(ids)"))
    }
    func setTags(_ ids: [ChatTag.ID], for ref: ConversationRef) async throws -> [ChatTag.ID] {
        try await record(.change("tags \(ref.id) \(ids)"))
        return ids
    }
}

extension FakeBackend {
    func incomingCalls() async throws -> [IncomingCall] {
        try await read("incoming calls")
        return ringing
    }
    func send(_ command: CallCommand, to contact: Int64) async throws {
        callCommands.append((contact, command))
        try await record(.change("call \(command.name) \(contact)"))
    }
    func callSettings() async throws -> CallSettings {
        try await read("call settings")
        return callOptions
    }
    func set(_ settings: CallSettings) async throws {
        try await record(.change("call settings"))
        callOptions = settings
    }
    func set(ringing: [IncomingCall]) { self.ringing = ringing }
    func set(callOptions: CallSettings) { self.callOptions = callOptions }
}

extension CallCommand {
    var name: String {
        switch self {
        case .invite: "invite"
        case .reject: "reject"
        case .offer: "offer"
        case .answer: "answer"
        case .extra: "extra"
        case .end: "end"
        case .status(let status): "status \(status.rawValue)"
        }
    }
}

/// Takes every file for something else than an image, unless it is told otherwise.
struct FakeImages: ImageCleaner {
    var file: @Sendable (URL) async throws -> ImageFormat? = { _ in nil }
    /// Before a photo is made in full size.
    var photo: @Sendable () async throws -> Void = {}
    static let fullSize = Data("full size".utf8)

    func cleanFile(at url: URL, into copy: URL) async throws -> ImageFormat? {
        try await file(url)
    }
    func cleanPhoto(_ data: Data, isFullSize: Bool) async throws -> CleanImage {
        if isFullSize { try await photo() }
        return CleanImage(data: isFullSize ? Self.fullSize : data, format: .jpeg)
    }
}

extension ShellModel {
    convenience init(
        backend: any ChatBackend, requiresAuthentication: Bool = false,
        authenticate: @escaping Authenticate = { true },
        decode: @escaping DecodePicture = { _, _ in nil },
        images: any ImageCleaner = FakeImages(), voice: VoiceTools? = nil,
        drafts: (any DraftStore)? = nil,
        calls: CallCenter? = nil,
        mover: (any MoveTransport)? = nil, forgetDevice: @escaping @MainActor () -> Void = {},
        askForAlerts: @escaping @Sendable () async -> Bool = { true }
    ) {
        self.init(
            isCoreLinked: true, requiresAuthentication: requiresAuthentication, drafts: drafts,
            voice: voice, calls: calls,
            backend: backend, authenticate: authenticate, decode: decode, images: images,
            mover: mover, forgetDevice: forgetDevice, askForAlerts: askForAlerts)
    }

    /// Of the only attachment, for tests that have one.
    var attachmentPicture: (any DecodedPicture)? { attachments.first?.picture }
    var draftPreview: DraftPreview? { attachments.first?.preview }
    var openedPreview: DraftPreview? {
        if case .draft(_, let preview) = sheet { preview } else { nil }
    }
    func openDraft() { if let id = attachments.first?.id { openDraft(id) } }

    /// The composer's button, and the answer of the core. A test that holds the answer uses `submit`.
    func send(_ text: String) async -> Bool {
        if editTarget != nil { return await saveEdit(text) }
        guard let id = submit(text) else { return false }
        _ = await settle { !outgoing.contains { $0.id == id && $0.failure == nil } }
        return !outgoing.contains { $0.id == id }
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
