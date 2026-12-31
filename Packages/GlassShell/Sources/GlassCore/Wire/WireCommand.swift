// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// Every command this app sends. The grammar is `chatCommandP` in the pinned core,
/// `src/Simplex/Chat/Library/Commands.hs`.
public enum WireCommand: Equatable, Sendable {
    case showActiveUser
    case createUser(displayName: String, fullName: String)
    case setFilePaths(CorePaths)
    case encryptLocalFiles
    case start
    case suspend(microseconds: Int)
    case activate
    case networkInfo(NetworkInfo)
    case version
    /// Ends the core's work until the next start. While it is stopped, the core must not be
    /// suspended: the next start would never return.
    case stop
    case exportArchive(path: String)
    /// Overwrites the store it is sent to without looking at the archive first, so it only ever goes
    /// to a staged one. `temporary` is where the core unpacks.
    case importArchive(path: String, temporary: String)
    /// Changes the passphrase. Reports success for a damaged database as well, so check that first.
    case encryptDatabase(from: String, to: String)
    case checkDatabase(Database, DatabaseCheck)

    case users
    case activateUser(Int64)
    case updateProfile(user: Int64, JSONValue)
    case setUserOption(user: Int64, ChatProfile.Option, Bool)
    case muteUser(Int64, Bool)
    case deleteUser(Int64)

    case chats(user: Int64)
    /// `matching` is the rest of the command, whatever it contains.
    case chat(ConversationRef, before: Int64?, count: Int, matching: String? = nil)
    /// `asGroup` is how an owner writes in a channel. In any other chat the core refuses it.
    case send(
        ConversationRef, text: String, quoting: Int64?, file: StagedFile? = nil,
        asGroup: Bool = false, mentions: Mentions.Names = [:])
    /// `content` is the record of an attachment, which goes back with the new caption. The core takes
    /// plain text instead, and then the picture is gone.
    case updateMessage(
        ConversationRef, id: Int64, text: String, content: JSONValue? = nil,
        mentions: Mentions.Names = [:])
    case react(ConversationRef, id: Int64, emoji: String, Bool)
    case reactionMembers(user: Int64, group: Int64, id: Int64, emoji: String)
    case forward(to: ConversationRef, from: ConversationRef, ids: [Int64], asGroup: Bool = false)
    case messageInfo(ConversationRef, id: Int64)
    case receiveFile(Int64, approvesServers: Bool)
    case cancelFile(Int64)
    case deleteMessages(ConversationRef, ids: [Int64], forEveryone: Bool)
    case markRead(ConversationRef)
    case setUnread(ConversationRef, Bool)
    case deleteChat(ConversationRef)
    case clearChat(ConversationRef)
    case setChatSettings(ConversationRef, JSONValue)
    case retention(user: Int64)
    /// Seconds, or zero to keep everything.
    case setRetention(user: Int64, Int)
    /// Nil follows the profile.
    case setChatRetention(user: Int64, ConversationRef, Int?)

    case tags(user: Int64)
    case createTag(ChatTag.Draft)
    case updateTag(Int64, ChatTag.Draft)
    case deleteTag(Int64)
    case reorderTags([Int64])
    case setTags(ConversationRef, [Int64])

    case acceptContact(request: Int64, incognito: Bool)
    case rejectContact(request: Int64)
    case acceptMemberContact(Int64)

    case showAddress(user: Int64)
    case createAddress(user: Int64)
    case deleteAddress(user: Int64)
    case setAddressSettings(user: Int64, JSONValue)
    case rotateAddressKeys(user: Int64)
    case createInvitation(user: Int64, incognito: Bool)
    case setConnectionIncognito(connection: Int64, incognito: Bool)
    case plan(user: Int64, ConnectLink)
    case connect(user: Int64, InviteLink, incognito: Bool)
    case prepareContact(user: Int64, InviteLink, JSONValue)
    case prepareGroup(user: Int64, InviteLink, direct: Bool, JSONValue)
    case connectPrepared(ConversationRef, incognito: Bool)
    case reconnect(user: Int64, contact: Int64, incognito: Bool)

    case contactInfo(Int64)
    case setContactAlias(Int64, String)
    case setContactPreferences(Int64, JSONValue)
    case securityCode(contact: Int64)
    case verify(contact: Int64, code: String?)
    case switchContact(Int64)
    case syncContact(Int64, force: Bool)

    case createGroup(user: Int64, name: String, incognito: Bool)
    case createChannel(user: Int64, name: String, relays: [Int64])
    case relays(group: Int64)
    case groupInfo(Int64)
    case updateGroup(Int64, JSONValue)
    case groupLink(Int64)
    case createGroupLink(Int64, GroupRole)
    case setGroupLinkRole(Int64, GroupRole)
    case deleteGroupLink(Int64)
    case addMember(group: Int64, contact: Int64)
    case members(group: Int64)
    case joinGroup(Int64)
    case leaveGroup(Int64)
    case setRole(group: Int64, member: Int64, GroupRole)
    case block(group: Int64, member: Int64, Bool)
    /// `withMessages` also deletes what they wrote, for everyone.
    case removeMember(group: Int64, member: Int64, withMessages: Bool = false)
    case createMemberContact(group: Int64, member: Int64)
    case inviteMemberContact(Int64)

    /// One step of the call with a contact.
    case call(Int64, CallCommand)
    /// Calls that still ring.
    case callInvitations

    case network
    case setNetwork(JSONValue)
    /// The saved settings, or these where nothing was saved.
    case appSettings(default: JSONValue)
    /// Replaces the whole record, so it has to start from the saved one.
    case saveAppSettings(JSONValue)
    case subscriptions(user: Int64)
    case serverStats(user: Int64)
    case resetServerStats
    case reconnectServers
    case operators
    case setOperators(JSONValue)
    case servers(user: Int64)
    case setServers(user: Int64, JSONValue)
    case validateServers(user: Int64, JSONValue)
    case testServer(user: Int64, ServerAddress)

    public var text: String {
        switch self {
        case .showActiveUser: "/u"
        case .createUser(let displayName, let fullName):
            "/_create user "
                + Self.json(
                    NewUser(profile: Profile(displayName: displayName, fullName: fullName)))
        case .setFilePaths(let paths): "/set file paths " + Self.json(paths)
        case .encryptLocalFiles: "/_files_encrypt on"
        case .start: "/_start main=on snd_files=on"
        case .suspend(let microseconds): "/_app suspend \(microseconds)"
        case .activate: "/_app activate restore=on"
        case .networkInfo(let info): "/_network info " + Self.json(info)
        case .version: "/version"
        case .stop: "/_stop"
        case .exportArchive(let path): "/_db export " + Self.json(["archivePath": path])
        case .importArchive(let path, let temporary):
            "/_db import "
                + Self.json(["archivePath": path, "parentTempDirectory": temporary])
        case .encryptDatabase(let old, let new):
            "/_db encryption " + Self.json(["currentKey": old, "newKey": new])
        case .checkDatabase(let database, let check):
            "/sql \(database.rawValue) PRAGMA \(check.rawValue)"

        case .users: "/users"
        case .activateUser(let user): "/_user \(user)"
        case .updateProfile(let user, let profile): "/_profile \(user) \(Self.json(profile))"
        case .setUserOption(let user, .contactReceipts, let on):
            "/_set receipts contacts \(user) \(Self.onOff(on)) clear_overrides=off"
        case .setUserOption(let user, .groupReceipts, let on):
            "/_set receipts groups \(user) \(Self.onOff(on)) clear_overrides=off"
        case .setUserOption(let user, .memberContacts, let on):
            "/_set accept member contacts \(user) \(Self.onOff(on))"
        case .setUserOption(let user, .groupInvitations, let on):
            "/_set accept group invitations \(user) \(Self.onOff(on))"
        case .muteUser(let user, let muted): "/_\(muted ? "mute" : "unmute") user \(user)"
        case .deleteUser(let user): "/_delete user \(user) del_smp=on"

        case .chats(let user): "/_get chats \(user) pcc=on"
        case .chat(let ref, let before, let count, let text):
            "/_get chat \(ref.id) " + (before.map { "before=\($0) " } ?? "") + "count=\(count)"
                + (text.map { " search=\($0)" } ?? "")
        case .send(let ref, let text, let quoting, let file, let asGroup, let mentions):
            (ref.isNotes
                ? "/_create \(ref.id) json "
                : "/_send \(ref.id)\(asGroup ? "(as_group=on)" : "") "
                    + "live=off ttl=default sign=off json ")
                + Self.json([
                    ComposedMessage(text: text, quoting: quoting, file: file, mentions: mentions)
                ])
        case .updateMessage(let ref, let id, let text, let content, let mentions):
            "/_update item \(ref.id) \(id) live=off json "
                + Self.json(UpdatedMessage(text: text, content: content, mentions: mentions))
        case .react(let ref, let id, let emoji, let on):
            "/_reaction \(ref.id) \(id) \(Self.onOff(on)) \(Self.json(EmojiReaction(emoji: emoji)))"
        case .reactionMembers(let user, let group, let id, let emoji):
            "/_reaction members \(user) #\(group) \(id) \(Self.json(EmojiReaction(emoji: emoji)))"
        case .forward(let target, let source, let ids, let asGroup):
            "/_forward \(target.id)\(asGroup ? " as_group=on" : "") \(source.id) "
                + "\(Self.list(ids)) ttl=default"
        case .messageInfo(let ref, let id): "/_get item info \(ref.id) \(id)"
        case .receiveFile(let id, let approves):
            "/freceive \(id) approved_relays=\(Self.onOff(approves)) encrypt=on"
        case .cancelFile(let id): "/fcancel \(id)"
        case .deleteMessages(let ref, let ids, let forEveryone):
            "/_delete item \(ref.id) \(Self.list(ids)) "
                + (forEveryone ? "broadcast" : "internal")
        case .markRead(let ref): "/_read chat \(ref.id)"
        case .setUnread(let ref, let on): "/_unread chat \(ref.id) \(Self.onOff(on))"
        case .deleteChat(let ref): "/_delete \(ref.id) full notify=on"
        case .clearChat(let ref): "/_clear chat \(ref.id)"
        case .setChatSettings(let ref, let settings):
            "/_settings \(ref.id) \(Self.json(settings))"
        case .retention(let user): "/_ttl \(user)"
        case .setRetention(let user, let seconds): "/_ttl \(user) \(seconds)"
        case .setChatRetention(let user, let ref, let seconds):
            "/_ttl \(user) \(ref.id) \(seconds.map(String.init) ?? "default")"

        case .tags(let user): "/_get tags \(user)"
        case .createTag(let draft): "/_create tag \(Self.json(draft))"
        case .updateTag(let id, let draft): "/_update tag \(id) \(Self.json(draft))"
        case .deleteTag(let id): "/_delete tag \(id)"
        case .reorderTags(let ids): "/_reorder tags \(Self.list(ids))"
        case .setTags(let ref, let ids):
            ids.isEmpty ? "/_tags \(ref.id)" : "/_tags \(ref.id) \(Self.list(ids))"

        case .acceptContact(let request, let incognito):
            "/_accept \(Self.incognito(incognito)) \(request)"
        case .rejectContact(let request): "/_reject \(request)"
        case .acceptMemberContact(let contact): "/_accept member contact @\(contact)"

        case .showAddress(let user): "/_show_address \(user)"
        case .createAddress(let user): "/_address \(user)"
        case .deleteAddress(let user): "/_delete_address \(user)"
        case .setAddressSettings(let user, let settings):
            "/_address_settings \(user) \(Self.json(settings))"
        case .rotateAddressKeys(let user): "/_rotate_address_keys \(user)"
        case .createInvitation(let user, let incognito):
            "/_connect \(user) \(Self.incognito(incognito))"
        case .setConnectionIncognito(let connection, let incognito):
            "/_set incognito :\(connection) \(Self.onOff(incognito))"
        case .plan(let user, let link): "/_connect plan \(user) \(link.value)"
        case .connect(let user, let link, let incognito):
            "/_connect \(user) \(Self.incognito(incognito)) \(Self.argument(link))"
        case .prepareContact(let user, let link, let data):
            "/_prepare contact \(user) \(Self.argument(link)) \(Self.json(data))"
        case .prepareGroup(let user, let link, let direct, let data):
            "/_prepare group \(user) \(Self.argument(link)) direct=\(Self.onOff(direct)) "
                + Self.json(data)
        case .connectPrepared(.group(let id), let incognito):
            "/_connect group #\(id) \(Self.incognito(incognito))"
        case .connectPrepared(let ref, let incognito):
            "/_connect contact \(ref.id) \(Self.incognito(incognito))"
        case .reconnect(let user, let contact, let incognito):
            "/_connect contact \(user) \(Self.incognito(incognito)) \(contact)"

        case .contactInfo(let id): "/_info @\(id)"
        case .setContactAlias(let id, let alias):
            alias.isEmpty ? "/_set alias @\(id)" : "/_set alias @\(id) \(alias)"
        case .setContactPreferences(let id, let preferences):
            "/_set prefs @\(id) \(Self.json(preferences))"
        case .securityCode(let id): "/_get code @\(id)"
        case .verify(let id, let code?): "/_verify code @\(id) \(code)"
        case .verify(let id, nil): "/_verify code @\(id)"
        case .switchContact(let id): "/_switch @\(id)"
        case .syncContact(let id, let force): "/_sync @\(id)\(force ? " force=on" : "")"

        case .createGroup(let user, let name, let incognito):
            "/_group \(user) \(Self.incognito(incognito)) "
                + Self.json(GroupProfile(displayName: name))
        case .createChannel(let user, let name, let relays):
            "/_public group \(user) \(Self.incognito(false)) \(Self.list(relays)) "
                + Self.json(ChannelProfile(displayName: name))
        case .relays(let group): "/_get relays #\(group)"
        case .groupInfo(let id): "/_info #\(id)"
        case .updateGroup(let id, let profile): "/_group_profile #\(id) \(Self.json(profile))"
        case .groupLink(let id): "/_get link #\(id)"
        case .createGroupLink(let id, let role): "/_create link #\(id) \(role.rawValue)"
        case .setGroupLinkRole(let id, let role): "/_set link role #\(id) \(role.rawValue)"
        case .deleteGroupLink(let id): "/_delete link #\(id)"
        case .addMember(let group, let contact): "/_add #\(group) \(contact) member"
        case .members(let group): "/_members #\(group)"
        case .joinGroup(let group): "/_join #\(group)"
        case .leaveGroup(let group): "/_leave #\(group)"
        case .setRole(let group, let member, let role):
            "/_member role #\(group) \(member) \(role.rawValue)"
        case .block(let group, let member, let on):
            "/_block #\(group) \(member) blocked=\(Self.onOff(on))"
        case .removeMember(let group, let member, let withMessages):
            "/_remove #\(group) \(member) messages=\(Self.onOff(withMessages))"
        case .createMemberContact(let group, let member):
            "/_create member contact #\(group) \(member)"
        case .inviteMemberContact(let contact): "/_invite member contact @\(contact)"

        case .call(let contact, .invite(let type)):
            "/_call invite @\(contact) \(Self.json(type))"
        case .call(let contact, .reject): "/_call reject @\(contact)"
        case .call(let contact, .offer(let offer)):
            "/_call offer @\(contact) \(Self.json(offer))"
        case .call(let contact, .answer(let session)):
            "/_call answer @\(contact) \(Self.json(session))"
        case .call(let contact, .extra(let info)):
            "/_call extra @\(contact) \(Self.json(info))"
        case .call(let contact, .end): "/_call end @\(contact)"
        case .call(let contact, .status(let status)):
            "/_call status @\(contact) \(status.rawValue)"
        case .callInvitations: "/_call get"

        case .network: "/network"
        case .setNetwork(let config): "/_network \(Self.json(config))"
        case .appSettings(let defaults): "/_get app settings \(Self.json(defaults))"
        case .saveAppSettings(let settings): "/_save app settings \(Self.json(settings))"
        case .subscriptions(let user): "/get subs total \(user)"
        case .serverStats(let user): "/get servers summary \(user)"
        case .resetServerStats: "/reset servers stats"
        case .reconnectServers: "/reconnect"
        case .operators: "/_operators"
        case .setOperators(let operators): "/_operators \(Self.json(operators))"
        case .servers(let user): "/_servers \(user)"
        case .setServers(let user, let servers): "/_servers \(user) \(Self.json(servers))"
        case .validateServers(let user, let servers):
            "/_validate_servers \(user) \(Self.json(servers))"
        case .testServer(let user, let server): "/_server test \(user) \(server.text)"
        }
    }

    private static func list(_ ids: [Int64]) -> String {
        ids.map(String.init).joined(separator: ",")
    }

    private static func onOff(_ on: Bool) -> String { on ? "on" : "off" }

    private static func incognito(_ on: Bool) -> String { "incognito=\(onOff(on))" }

    private static func argument(_ link: InviteLink) -> String {
        [link.full, link.short].compactMap(\.self).joined(separator: " ")
    }

    private static func json(_ value: some Encodable) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else {
            preconditionFailure("command arguments are plain strings and numbers")
        }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Folders the core creates and uses for attachments.
public struct CorePaths: Encodable, Equatable, Sendable {
    let appFilesFolder: String
    let appTempFolder: String
    let appAssetsFolder: String

    public init(files: String, temporary: String, assets: String) {
        appFilesFolder = files
        appTempFolder = temporary
        appAssetsFolder = assets
    }
}

public struct NetworkInfo: Encodable, Equatable, Sendable {
    public enum Kind: String, Encodable, Sendable {
        case none
        case cellular
        case wifi
        case ethernet
        case other
    }

    let networkType: Kind
    let online: Bool

    public init(kind: Kind, isOnline: Bool) {
        networkType = kind
        online = isOnline
    }
}

/// The core keeps two databases beside each other.
public enum Database: String, CaseIterable, Sendable {
    case chat
    case agent
}

public enum DatabaseCheck: String, Sendable {
    /// Compares every page with its signature. Returns only the bad ones.
    case pages = "cipher_integrity_check"
    /// Returns `ok`, or what is wrong.
    case structure = "quick_check"
}

private struct Profile: Encodable {
    let displayName: String
    let fullName: String
}

private struct NewUser: Encodable {
    let profile: Profile
    let pastTimestamp = false
}

private struct GroupProfile: Encodable {
    struct Preferences: Encodable {
        struct Preference: Encodable {
            let enable: String
        }
        let history: Preference
    }

    let displayName: String
    let fullName = ""
    /// Upstream's app also turns history on, so new members see recent messages.
    let groupPreferences = Preferences(history: .init(enable: "on"))
}

/// Like upstream's app: new subscribers see recent posts, and there is no chat with the admins.
private struct ChannelProfile: Encodable {
    struct Preferences: Encodable {
        let history = ["enable": "on"]
        let support = ["enable": "off"]
    }

    let displayName: String
    let fullName = ""
    let groupPreferences = Preferences()
}

private struct MessageContent: Encodable {
    let type: String
    let text: String
    let image: String?
    let duration: Int?

    init(text: String, file: StagedFile? = nil) {
        self.text = text
        switch file?.kind {
        case nil: (type, image, duration) = ("text", nil, nil)
        case .file: (type, image, duration) = ("file", nil, nil)
        case .photo(let preview): (type, image, duration) = ("image", preview, nil)
        case .video(let preview, let seconds): (type, image, duration) = ("video", preview, seconds)
        case .voice(let seconds): (type, image, duration) = ("voice", nil, seconds)
        }
    }
}

private struct ComposedMessage: Encodable {
    let fileSource: FileSource?
    let quotedItemId: Int64?
    let msgContent: MessageContent
    let mentions: Mentions.Names

    init(text: String, quoting: Int64?, file: StagedFile?, mentions: Mentions.Names) {
        self.mentions = mentions
        fileSource = file?.source
        quotedItemId = quoting
        msgContent = MessageContent(text: text, file: file)
    }
}

private struct UpdatedMessage: Encodable {
    let msgContent: JSONValue
    let mentions: Mentions.Names

    init(text: String, content: JSONValue?, mentions: Mentions.Names) {
        self.mentions = mentions
        var content = content ?? .object(["type": .string("text")])
        content["text"] = .string(text)
        msgContent = content
    }
}

private struct EmojiReaction: Encodable {
    let type = "emoji"
    let emoji: String
}
