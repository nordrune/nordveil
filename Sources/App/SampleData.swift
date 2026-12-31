// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import GlassCore

/// Layout fixtures for builds without the core. A linked build never creates this.
actor SampleBackend: ChatBackend {
    nonisolated let events = AsyncStream<CoreEvent> { _ in }

    #if DEBUG
        private var chats = SampleBackend.fixtures
    #else
        private var chats: [Conversation] = []
    #endif
    private var nextID: Int64 = 100
    /// What is staged, in memory only, so the composer can be tried without the core.
    fileprivate var files: [String: Data] = [:]
    fileprivate let captures = TemporaryExports(
        root: TemporaryExports.captureFolder,
        protection: [.protectionKey: FileProtectionType.complete])

    private var users = [ChatProfile(userID: 0, displayName: "Sample", bio: "Layout sample")]
    private var activeID: Int64 = 0
    private var addressSettings = AddressSettings()
    private var details = ContactDetails(name: "Sample contact", identity: .profile("Sample"))
    private var groupSettings = ChatSettings()
    private var groupPreferences = GroupPreferences()
    private var groupLink: GroupLink?
    private var networkConfig = NetworkConfig()
    private var serverList = SampleBackend.sampleServers
    private var options = PrivacyOptions()
    private var callOptions = CallSettings()
    private var keptSeconds = Retention.never
    private var labels = [
        ChatTag(id: 1, emoji: "🏔", text: "Trips"), ChatTag(id: 2, text: "Work"),
    ]

    func start() async throws -> ChatProfile? { users.first { $0.userID == activeID } }

    func version() async throws -> VersionInfo { throw Self.unavailable }
    func runRawCommand(_ command: String) async throws -> String { throw Self.unavailable }
    func conversations() async throws -> [Conversation] { chats }

    func page(
        of ref: ConversationRef, before cursor: Int64?, matching text: String?
    ) async throws -> MessagePage {
        guard let chat = chats.first(where: { $0.ref == ref }) else { throw ChatFailure.notFound }
        let messages = Self.messages.filter {
            text.map($0.summary.localizedCaseInsensitiveContains) ?? true
        }
        return MessagePage(conversation: chat, messages: messages, cursor: nil, hasOlder: false)
    }

    func send(
        _ text: String, mentions: Mentions.Names, file: StagedFile?, to ref: ConversationRef,
        asGroup: Bool, quoting: Int64?
    ) async throws -> [ChatEntry] {
        guard let chat = chats.first(where: { $0.ref == ref }) else { throw ChatFailure.notFound }
        nextID += 1
        let kind: Message.Attachment? =
            switch file?.kind {
            case .photo: .photo
            case .video(_, let seconds): .video(seconds: seconds)
            case .voice(let seconds): .voice(seconds: seconds)
            case .file: .file(name: file?.name ?? "")
            case nil: nil
            }
        let message = Message(
            id: nextID,
            body: kind.map { Message.Body.attachment($0, caption: text) } ?? .text(text),
            isOutgoing: true, sentAt: .now, delivery: .sent)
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
    func setUnread(_ isUnread: Bool, _ ref: ConversationRef) async throws {}
    func update(
        _ message: Message, in ref: ConversationRef, text: String, mentions: Mentions.Names
    ) async throws -> ChatEntry? {
        throw Self.unavailable
    }
    func react(
        _ emoji: String, _ isOn: Bool, to id: Int64, in ref: ConversationRef
    ) async throws -> ChatEntry? { throw Self.unavailable }
    func forward(
        _ ids: [Int64], from source: ConversationRef, to target: ConversationRef, asGroup: Bool
    ) async throws -> [ChatEntry] { throw Self.unavailable }
    func info(of id: Int64, in ref: ConversationRef) async throws -> MessageInfo {
        guard let message = Self.messages.first(where: { $0.id == id }) else {
            throw ChatFailure.notFound
        }
        return MessageInfo(message: message)
    }
    func remove(_ conversation: Conversation) async throws {
        chats.removeAll { $0.id == conversation.id }
    }
    func clear(_ ref: ConversationRef) async throws {}
    func set(_ settings: ChatSettings, for ref: ConversationRef) async throws {
        if case .group = ref { groupSettings = settings } else { edit(settings: settings) }
    }
    func accept(_ conversation: Conversation, incognito: Bool) async throws -> Conversation {
        throw Self.unavailable
    }

    func createInvitation(incognito: Bool) async throws -> Conversation {
        nextID += 1
        let chat = Self.invite(nextID, incognito: incognito)
        chats.append(chat)
        return chat
    }
    func setIncognito(_ incognito: Bool, connection: Int64) async throws -> Conversation {
        Self.invite(connection, incognito: incognito)
    }
    func offer(for link: ConnectLink) async throws -> ConnectOffer {
        ConnectOffer(title: "Sample link", audience: .request, step: .connect(Self.link))
    }
    func connect(_ offer: ConnectOffer, incognito: Bool) async throws -> Conversation {
        throw Self.unavailable
    }

    fileprivate static let unavailable = ChatFailure.other("core not linked")

    fileprivate static let link = InviteLink(
        full: "simplex:/sample#only", short: "https://sample.invalid/i#only")

    private static func invite(_ id: Int64, incognito: Bool) -> Conversation {
        Conversation(
            ref: .pending(id), name: "Invite link", status: .invite(link), lastActivity: .now,
            isIncognito: incognito)
    }

    private static let messages = [
        Message(
            id: 1, body: .text("This is layout sample data."), isOutgoing: false,
            sender: "Sample", senderMemberID: 1, sentAt: .now.addingTimeInterval(-120)),
        Message(
            id: 2, body: .text("Nothing here was sent."), isOutgoing: true,
            sentAt: .now.addingTimeInterval(-60), delivery: .delivered,
            quote: .init(messageID: 1, sender: "Sample", text: "This is layout sample data.")),
        formatted(3, isOutgoing: false), formatted(4, isOutgoing: true),
    ]

    /// Every format on both kinds of bubbles.
    private static func formatted(_ id: Int64, isOutgoing: Bool) -> Message {
        let inks = TextInk.allCases.flatMap {
            [MessageSpan($0.rawValue, .coloured($0)), MessageSpan(" ")]
        }
        var spans: [MessageSpan] =
            [
                MessageSpan("Bold", .bold), MessageSpan(" "), MessageSpan("italic", .italic),
                MessageSpan(" "), MessageSpan("strike", .strikethrough), MessageSpan(" "),
                MessageSpan("let code", .monospace), MessageSpan(" "),
                MessageSpan("small", .small), MessageSpan(" "),
            ]
        spans += inks
        spans += [
            MessageSpan("\nHidden: "), MessageSpan("the sample secret", .spoiler),
            MessageSpan("\n"), MessageSpan("web page", .link("https://sample.invalid")),
            MessageSpan(" "), MessageSpan("a@sample.invalid", .link("mailto:a@sample.invalid")),
            MessageSpan(" "),
            MessageSpan("Contact address (via sample.invalid)", .connect(link.full)),
            MessageSpan("\n"), MessageSpan("@You", .mention(memberID: "sample-own")),
            MessageSpan(" "), MessageSpan("@Sample member", .mention(memberID: "sample-1")),
            MessageSpan(" "), MessageSpan("/help", .command("/help")),
        ]
        return Message(
            id: id, body: .text("Every format"), isOutgoing: isOutgoing,
            sender: isOutgoing ? nil : "Sample", senderMemberID: isOutgoing ? nil : 1,
            sentAt: .now.addingTimeInterval(Double(id) - 50),
            delivery: isOutgoing ? .delivered : nil, spans: spans)
    }

    #if DEBUG
        private static let fixtures = [
            Conversation(
                ref: .contact(1), name: "Sample contact", lastActivity: .now, unread: 1,
                preview: messages[1], lastItemID: 2, hasCommands: true),
            Conversation(
                ref: .group(1), name: "Sample group",
                lastActivity: .now.addingTimeInterval(-3_600), preview: messages[0], lastItemID: 2,
                group: access),
            Conversation(
                ref: .notes(1), name: "Notes to self",
                lastActivity: .now.addingTimeInterval(-5_400)),
            Conversation(
                ref: .contact(2), name: "Sample request", status: .request(.contact(1)),
                lastActivity: .now.addingTimeInterval(-7_200)),
        ]
    #endif
}

// MARK: Files

extension SampleBackend {
    func stagePhoto(_ photo: CleanImage) async throws -> StagedFile {
        keep(photo.data, "photo.jpg", .photo(preview: ""))
    }
    func stageFile(at url: URL, name: String) async throws -> StagedFile {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        return keep(try Data(contentsOf: url), name, .file)
    }
    func reserveCapture(name: String) async throws -> URL { try await captures.reserve(name: name) }
    func stageVoice(at file: URL, seconds: Int) async throws -> StagedFile {
        let data = try Data(contentsOf: file)
        await captures.remove(file)
        return keep(data, "voice.m4a", .voice(seconds: seconds))
    }
    func stageVideo(at file: URL, _ clip: VideoClip) async throws -> StagedFile {
        let data = try Data(contentsOf: file)
        await captures.remove(file)
        return keep(data, "video.mp4", .video(preview: "", seconds: clip.seconds))
    }
    private func keep(_ data: Data, _ name: String, _ kind: StagedFile.Kind) -> StagedFile {
        let unique = FileName.unique(FileName.safe(name)) { files[$0] != nil }
        files[unique] = data
        return StagedFile(
            source: FileSource(name: unique, key: "", nonce: ""), kind: kind,
            size: Int64(data.count))
    }
    func removeCapture(_ file: URL) async { await captures.remove(file) }
    func discard(_ file: StagedFile) async { files[file.name] = nil }
    func receive(_ file: Int64, approvesServers: Bool) async throws -> ChatEntry {
        throw Self.unavailable
    }
    func cancel(_ file: Int64) async throws -> ChatEntry? { throw Self.unavailable }
    func contents(of source: FileSource) async throws -> Data {
        guard let data = files[source.filePath] else { throw ChatFailure.unreadableFile }
        return data
    }
    func export(_ source: FileSource, name: String) async throws -> URL {
        let data = try await contents(of: source)
        return try await captures.make(name: name) { try data.write(to: $0) }
    }
    func removeExport(_ file: URL) async { await captures.remove(file) }
    func removeExports(keepsCaptures: Bool) async {
        if !keepsCaptures { await captures.removeAll() }
    }
    func hasFiles(_ sources: [FileSource]) async throws -> Bool {
        sources.allSatisfy { files[$0.filePath] != nil }
    }
    func fileUsage() async throws -> FileUsage { FileUsage(count: 0, bytes: 0) }
    func removeAllFiles() async throws {}
}

// MARK: Settings and tags

extension SampleBackend {
    func privacy() async throws -> PrivacyOptions { options }
    func set(_ privacy: PrivacyOptions) async throws { options = privacy }
    func retention() async throws -> Int { keptSeconds }
    func setRetention(_ seconds: Int) async throws { keptSeconds = seconds }
    func setRetention(_ seconds: Int?, for ref: ConversationRef) async throws {
        throw Self.unavailable
    }

    func tags() async throws -> [ChatTag] { labels }
    func createTag(_ draft: ChatTag.Draft) async throws -> [ChatTag] {
        nextID += 1
        labels.append(ChatTag(id: nextID, emoji: draft.emoji, text: draft.text))
        return labels
    }
    func updateTag(_ id: ChatTag.ID, _ draft: ChatTag.Draft) async throws {
        labels = labels.map {
            $0.id == id ? ChatTag(id: id, emoji: draft.emoji, text: draft.text) : $0
        }
    }
    func deleteTag(_ id: ChatTag.ID) async throws { labels.removeAll { $0.id == id } }
    func reorderTags(_ ids: [ChatTag.ID]) async throws {
        labels = ids.compactMap { id in labels.first { $0.id == id } }
    }
    func setTags(_ ids: [ChatTag.ID], for ref: ConversationRef) async throws -> [ChatTag.ID] {
        chats = chats.map { chat in
            var chat = chat
            if chat.ref == ref { chat.tags = ids }
            return chat
        }
        return ids
    }
}

// MARK: Profiles

extension SampleBackend {
    func profiles() async throws -> [ChatProfile] {
        users.map { user($0, isActive: $0.userID == activeID) }
    }

    func createProfile(displayName: String, fullName: String) async throws -> ChatProfile {
        nextID += 1
        let created = ChatProfile(userID: nextID, displayName: displayName, fullName: fullName)
        users.append(created)
        activeID = created.userID
        return created
    }

    func switchProfile(to id: Int64) async throws -> ChatProfile {
        guard let next = users.first(where: { $0.userID == id }) else { throw ChatFailure.notFound }
        activeID = id
        return user(next, isActive: true)
    }

    func deleteProfile(_ id: Int64) async throws { users.removeAll { $0.userID == id } }

    func muteProfile(_ id: Int64, _ isMuted: Bool) async throws {
        users = users.map { $0.userID == id ? user($0, isMuted: isMuted) : $0 }
    }

    func rename(_ names: ProfileNames) async throws { editActive { user($0, names: names) } }
    func set(_ preferences: ChatPreferences) async throws {
        editActive { user($0, preferences: preferences) }
    }
    func profileImage(from data: Data) async throws -> ProfileImage { throw Self.unavailable }
    func set(_ image: ProfileImage?) async throws { throw Self.unavailable }
    func set(_ option: ChatProfile.Option, _ isOn: Bool) async throws {
        editActive {
            user($0, options: isOn ? $0.options.union([option]) : $0.options.subtracting([option]))
        }
    }

    private func editActive(_ change: (ChatProfile) -> ChatProfile) {
        users = users.map { $0.userID == activeID ? change($0) : $0 }
    }

    private func user(
        _ old: ChatProfile, names: ProfileNames? = nil, isActive: Bool? = nil, isMuted: Bool? = nil,
        preferences: ChatPreferences? = nil, options: Set<ChatProfile.Option>? = nil
    ) -> ChatProfile {
        let names = names ?? old.names
        return ChatProfile(
            userID: old.userID, displayName: names.displayName, fullName: names.fullName,
            bio: names.bio, isActive: isActive ?? old.isActive, isMuted: isMuted ?? old.isMuted,
            unread: old.unread, preferences: preferences ?? old.preferences,
            options: options ?? old.options)
    }

    private var sampleAddress: ContactAddress {
        ContactAddress(link: Self.link, settings: addressSettings, allowsIncognito: true)
    }

    func address() async throws -> ContactAddress? { sampleAddress }
    func createAddress() async throws -> ContactAddress { sampleAddress }
    func deleteAddress() async throws { throw Self.unavailable }
    func set(_ settings: AddressSettings) async throws -> ContactAddress {
        addressSettings = settings
        return sampleAddress
    }
    func rotateAddressKeys() async throws -> ContactAddress { sampleAddress }

    func exportArchive() async throws -> ArchiveExport { throw Self.unavailable }
    func removeArchive() async {}
    func prepareMoveExport() async throws -> ArchiveExport { throw Self.unavailable }
    func sealMove() async throws { throw Self.unavailable }
    func cancelMoveExport() async throws {}
    func eraseStoreAfterMove() async throws { throw Self.unavailable }
    func importArchive(from url: URL, passphrase: String) async throws -> Int {
        throw Self.unavailable
    }
}

// MARK: Contacts and groups

extension SampleBackend {
    private static let access = GroupAccess(
        role: .owner, mustLeaveBeforeDelete: false, memberCount: 8, memberID: "sample-own")

    func contact(_ id: Int64) async throws -> ContactDetails { details }
    func setAlias(_ alias: String, contact: Int64) async throws -> Conversation {
        edit(alias: alias)
        guard var chat = chats.first(where: { $0.ref == .contact(contact) }) else {
            throw ChatFailure.notFound
        }
        chat.name = alias.isEmpty ? details.name : alias
        return chat
    }
    func set(_ preferences: ChatPreferences, contact: Int64) async throws {
        edit(preferences: preferences)
    }
    func securityCode(contact: Int64) async throws -> SecurityCode {
        SecurityCode("12345 67890 12345 67890 12345 67890 12345 67890")
    }
    func verify(_ code: SecurityCode?, contact: Int64) async throws -> Bool {
        edit(isVerified: code != nil)
        return code != nil
    }
    func switchServer(contact: Int64) async throws { throw Self.unavailable }
    func syncEncryption(contact: Int64, force: Bool) async throws { throw Self.unavailable }

    private func edit(
        alias: String? = nil, isVerified: Bool? = nil, settings: ChatSettings? = nil,
        preferences: ChatPreferences? = nil
    ) {
        details = ContactDetails(
            name: details.name, alias: alias ?? details.alias, identity: details.identity,
            isVerified: isVerified ?? details.isVerified, settings: settings ?? details.settings,
            preferences: preferences ?? details.preferences)
    }

    func createGroup(name: String, incognito: Bool) async throws -> Conversation {
        throw Self.unavailable
    }
    func group(_ id: Int64) async throws -> GroupDetails {
        GroupDetails(
            names: ProfileNames(displayName: "Sample group"),
            identity: .incognito("Random sample"), access: Self.access, settings: groupSettings,
            preferences: groupPreferences)
    }
    func members(of group: Int64) async throws -> [GroupMember] {
        [
            GroupMember(
                id: 1, name: "Sample member", role: .member, contactID: nil, isCurrent: true,
                isInvited: false, memberID: "sample-1"),
            GroupMember(
                id: 3, name: "My own word", role: .member, contactID: nil, isCurrent: true,
                isInvited: false, memberID: "sample-3", displayName: "Sample contact"),
            GroupMember(
                id: 2, name: "Sample invitation", role: .member, contactID: nil, isCurrent: false,
                isInvited: true),
        ]
            + (4...8).map {
                GroupMember(
                    id: $0, name: "Member\($0)", role: .member, contactID: nil, isCurrent: true,
                    isInvited: false, memberID: "sample-\($0)")
            }
    }
    func invite(contact: Int64, to group: Int64) async throws { throw Self.unavailable }
    func leave(group: Int64) async throws { throw Self.unavailable }
    func rename(group: Int64, _ names: ProfileNames) async throws -> Conversation {
        throw Self.unavailable
    }
    func set(_ image: ProfileImage?, group: Int64) async throws -> Conversation {
        throw Self.unavailable
    }
    func createChannel(name: String) async throws -> NewChannel { throw Self.unavailable }
    func relays(of channel: Int64) async throws -> [ChannelRelay] { [] }
    func set(_ preferences: GroupPreferences, group: Int64) async throws {
        groupPreferences = preferences
    }

    func link(of group: Int64) async throws -> GroupLink? { groupLink }
    func createLink(for group: Int64, role: GroupRole) async throws -> GroupLink {
        try await setLinkRole(role, group: group)
    }
    func setLinkRole(_ role: GroupRole, group: Int64) async throws -> GroupLink {
        let link = GroupLink(link: Self.link, role: role)
        groupLink = link
        return link
    }
    func deleteLink(of group: Int64) async throws { groupLink = nil }

    func setRole(_ role: GroupRole, member: Int64, group: Int64) async throws {
        throw Self.unavailable
    }
    func block(_ isBlocked: Bool, member: Int64, group: Int64) async throws {
        throw Self.unavailable
    }
    func remove(member: Int64, group: Int64, withMessages: Bool) async throws {
        throw Self.unavailable
    }
    func message(member: Int64, group: Int64) async throws -> Conversation {
        throw Self.unavailable
    }
}

// MARK: Network

extension SampleBackend {
    private static var sampleServers: ServerList {
        var list = ServerList()
        for text in ["smp://key@smp.sample.invalid", "xftp://key@xftp.sample.invalid"] {
            if let address = ServerAddress(text) { list.add(address) }
        }
        return list
    }

    func network() async throws -> NetworkConfig { networkConfig }
    func set(_ network: NetworkConfig) async throws { networkConfig = network }
    func reconnect() async throws {}
    func operators() async throws -> [ServerOperator] { [] }
    func set(_ operators: [ServerOperator]) async throws {}
    func servers() async throws -> ServerList { serverList }
    func set(_ servers: ServerList) async throws { serverList = servers }
    func test(_ server: ServerAddress) async throws -> ServerTest { throw Self.unavailable }
    func subscriptions() async throws -> Subscriptions {
        Subscriptions(active: 3, pending: 1, hasSession: true)
    }
    func serverStats() async throws -> ServerStats { throw Self.unavailable }
    func resetServerStats() async throws {}

    /// An invitation goes nowhere, so the call screen shows until nobody has answered.
    func incomingCalls() async throws -> [IncomingCall] { [] }
    func send(_ command: CallCommand, to contact: Int64) async throws {}
    func callSettings() async throws -> CallSettings { callOptions }
    func set(_ settings: CallSettings) async throws { callOptions = settings }
}
