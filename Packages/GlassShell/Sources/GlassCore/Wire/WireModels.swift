// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

// Readers for the core's records. Each keeps only the fields this app uses and turns them into
// `Conversation` and `Message` at once. Field names follow the pinned core's JSON.

extension InviteLink: Decodable {
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: WireKey.self)
        self.init(
            full: try fields.value("connFullLink"), short: try fields.optional("connShortLink"))
    }
}

struct WireProfile: Decodable {
    let profileId: Int64?
    let displayName: String
    let fullName: String
    let shortDescr: String?
    let localAlias: String?
    let contactLink: String?
    let image: String?
    let peerType: String?

    var name: String {
        if let localAlias, !localAlias.isEmpty { localAlias } else { displayName }
    }

    var detail: String? {
        if !fullName.isEmpty, fullName != displayName { fullName } else { shortDescr }
    }
}

/// `User`. `profile` stays raw as well, because an edit sends the whole record back.
struct WireUser: Decodable {
    let profile: ChatProfile
    let record: JSONValue
    let isHidden: Bool

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: WireKey.self)
        record = try fields.value("profile")
        isHidden = fields.has("viewPwdHash")
        let names: WireProfile = try fields.value("profile")
        let isActive: Bool = try fields.value("activeUser")
        let options: [(ChatProfile.Option, WireKey)] = [
            (.contactReceipts, "sendRcptsContacts"), (.groupReceipts, "sendRcptsSmallGroups"),
            (.memberContacts, "autoAcceptMemberContacts"),
            (.groupInvitations, "autoAcceptGroupInvitations"),
        ]
        profile = ChatProfile(
            userID: try fields.value("userId"), displayName: names.displayName,
            fullName: names.fullName, bio: names.shortDescr ?? "", isActive: isActive,
            isMuted: try !fields.value("showNtfs", as: Bool.self),
            preferences: ChatPreferences(raw: try fields.value("fullPreferences")),
            options: Set(
                try options.filter { try fields.value($0.1, as: Bool.self) }.map(\.0)),
            image: ProfileImage(names.image))
    }
}

struct WireConnection: Decodable {
    static let authErrorLimit = 10

    let id: Int64
    let status: String
    let level: Int
    let viaGroupLink: Bool
    let isDisabled: Bool
    let isIncognito: Bool
    let isVerified: Bool
    /// Both directions use keys that a quantum computer cannot break.
    let isQuantumResistant: Bool
    /// The newest chat protocol their app speaks.
    let peerVersion: Int

    private struct Versions: Decodable {
        let maxVersion: Int
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: WireKey.self)
        id = try fields.value("connId")
        status = try fields.sum("connStatus").tag
        level = try fields.value("connLevel")
        viaGroupLink = try fields.value("viaGroupLink")
        let authErrors: Int = try fields.value("authErrCounter")
        isDisabled = authErrors >= Self.authErrorLimit
        isIncognito = fields.has("customUserProfileId")
        isVerified = fields.has("connectionCode")
        isQuantumResistant =
            try fields.optional("pqSndEnabled") == true
            && fields.optional("pqRcvEnabled") == true
        peerVersion = (try? fields.value("peerChatVRange", as: Versions.self))?.maxVersion ?? 0
    }

    var ref: ConversationRef { .pending(id) }
}

struct WireContact: Decodable {
    /// `CALL_RECONNECT_VERSION` in the pinned app.
    private static let callResumeVersion = 22

    let conversation: Conversation
    let connection: WireConnection?
    let profile: WireProfile
    let settings: ChatSettings
    let preferences: ChatPreferences
    let retention: Int?
    /// False for people we only share a group with, deleted chats, and preset contact cards.
    let isListed: Bool

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: WireKey.self)
        let id: Int64 = try fields.value("contactId")
        let profile: WireProfile = try fields.value("profile")
        let connection: WireConnection? = try fields.optional("activeConn")
        let contactStatus: String = try fields.value("contactStatus")
        let request: Int64? = try fields.optional("contactRequestId")
        let isUsed: Bool = try fields.value("contactUsed")
        let isDeleted: Bool = try fields.value("chatDeleted")
        let isPrepared = fields.has("preparedContact")
        let hasMemberInvite = fields.has("groupDirectInv")
        let isUnsent =
            try fields.has("contactGroupMemberId")
            && !fields.value("contactGrpInvSent", as: Bool.self)
        let isActive = contactStatus == "active"
        let notStarted = connection == nil || connection?.status == "prepared"
        let undecided = notStarted || connection?.status == "new"

        let status: Conversation.Status =
            if !isActive {
                .closed("Contact deleted")
            } else if undecided, let request {
                .request(.contact(request))
            } else if undecided, hasMemberInvite {
                .request(.member)
            } else if undecided, isUnsent {
                .unsentInvite
            } else if notStarted, isPrepared {
                .prepared
            } else if let connection {
                switch connection.status {
                case "ready", "sndReady":
                    connection.isDisabled ? .closed("Connection disabled") : .ready
                case "failed": .closed("Connection failed")
                case "deleted": .closed("Connection deleted")
                default: .connecting
                }
            } else {
                .closed("Not connected")
            }

        let isCard =
            isActive && notStarted && profile.contactLink != nil && !isPrepared && request == nil
            && !hasMemberInvite
        let isDirect = connection.map { $0.level == 0 && !$0.viaGroupLink } ?? true
        isListed = !isCard && !isDeleted && (isDirect || isUsed)
        self.connection = connection
        self.profile = profile
        settings = ChatSettings(raw: try fields.value("chatSettings"))
        preferences = ChatPreferences(raw: try fields.value("userPreferences"))
        retention = try fields.optional("chatItemTTL")
        let merged: JSONValue? = try fields.optional("mergedPreferences")
        func allows(_ feature: ChatFeature) -> Bool {
            merged?[feature.rawValue]?["enabled"]?["forUser"]?.bool ?? true
        }
        conversation = Conversation(
            ref: .contact(id), name: profile.name, detail: profile.detail, status: status,
            lastActivity: fields.has("chatTs")
                ? try fields.date("chatTs") : try fields.date("updatedAt"),
            isIncognito: connection?.isIncognito ?? false, settings: settings,
            canReact: allows(.reactions), canSendFiles: allows(.files),
            canSendVoice: allows(.voice), canCall: allows(.calls),
            canResumeCalls: (connection?.peerVersion ?? 0) >= Self.callResumeVersion,
            image: ProfileImage(profile.image), tags: try fields.optional("chatTags") ?? [],
            isVerified: connection?.isVerified ?? false,
            hasCommands: profile.peerType == "bot" || merged?.hasCommands == true)
    }
}

struct WireMember: Decodable {
    static let current: Set = [
        "introduced", "intro-inv", "accepted", "announced", "connected", "complete", "creator",
    ]
    static let active: Set = ["connected", "complete", "creator"]
    static let pending: Set = ["pending_approval", "pending_review"]

    let groupMemberId: Int64
    let memberId: String?
    let memberRole: String
    let memberCategory: String
    let blockedByAdmin: Bool
    let memberContactProfileId: Int64
    let memberStatus: String
    let memberProfile: WireProfile
    let memberContactId: Int64?
    let activeConn: WireConnection?

    var member: GroupMember {
        GroupMember(
            id: groupMemberId, name: memberProfile.name, role: role,
            contactID: memberContactId, isCurrent: Self.current.contains(memberStatus),
            isInvited: memberStatus == "invited", isBlocked: blockedByAdmin,
            image: ProfileImage(memberProfile.image), memberID: memberId,
            displayName: memberProfile.displayName)
    }

    /// A role newer than this app gets no rights here.
    var role: GroupRole { GroupRole(rawValue: memberRole) ?? .observer }

    /// The core gives an incognito member a profile of its own.
    var isIncognito: Bool { memberProfile.profileId != memberContactProfileId }
}

struct WireGroup: Decodable {
    let conversation: Conversation
    let access: GroupAccess
    let membership: WireMember
    let settings: ChatSettings
    let preferences: GroupPreferences
    let retention: Int?
    /// `groupProfile` as it came, because an edit sends the whole record back.
    let record: JSONValue

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: WireKey.self)
        let id: Int64 = try fields.value("groupId")
        let profile: WireProfile = try fields.value("groupProfile")
        let alias: String = try fields.value("localAlias")
        let membership: WireMember = try fields.value("membership")
        let useRelays: Bool = try fields.value("useRelays")
        let summary = try fields.nestedContainer(keyedBy: WireKey.self, forKey: "groupSummary")
        let memberStatus = membership.memberStatus
        let isPrepared =
            if fields.has("preparedGroup") {
                try !fields.nestedContainer(keyedBy: WireKey.self, forKey: "preparedGroup")
                    .decode(Bool.self, forKey: "connLinkStartedConnection")
            } else {
                false
            }

        let status: Conversation.Status =
            if WireMember.active.contains(memberStatus) {
                membership.memberRole == "observer" ? .readOnly : .ready
            } else if isPrepared {
                .prepared
            } else {
                switch memberStatus {
                case "invited": .request(.group)
                case "rejected": .closed("Request to join rejected")
                case "removed": .closed("You were removed")
                case "left": .closed("You left")
                case "deleted": .closed("Group deleted")
                case "unknown": .closed("Not a member")
                default: .connecting
                }
            }

        access = GroupAccess(
            role: membership.role, isActive: WireMember.active.contains(memberStatus),
            isIncognito: membership.isIncognito, usesRelays: useRelays,
            mustLeaveBeforeDelete: membership.role != .owner
                && WireMember.current.union(WireMember.pending).contains(memberStatus),
            // The relays of a channel are members too, and only the other count leaves them out.
            memberCount: try summary.optional("publicMemberCount")
                ?? summary.value("currentMembers"),
            memberID: membership.memberId)
        self.membership = membership
        settings = ChatSettings(raw: try fields.value("chatSettings"))
        preferences = GroupPreferences(raw: try fields.value("fullGroupPreferences"))
        record = try fields.value("groupProfile")
        retention = try fields.optional("chatItemTTL")
        conversation = Conversation(
            ref: .group(id),
            name: alias.isEmpty ? profile.displayName : alias,
            detail: profile.detail,
            status: status,
            lastActivity: fields.has("chatTs")
                ? try fields.date("chatTs") : try fields.date("updatedAt"),
            group: access, isIncognito: access.isIncognito, settings: settings,
            canReact: preferences.allows(.reactions, for: access.role),
            canSendFiles: preferences.allows(.files, for: access.role),
            canSendVoice: preferences.allows(.voice, for: access.role),
            image: ProfileImage(profile.image), tags: try fields.optional("chatTags") ?? [],
            hasCommands: record["groupPreferences"]?.hasCommands == true)
    }
}

extension JSONValue {
    /// For the preferences of a contact or a group.
    fileprivate var hasCommands: Bool {
        guard case .array(let commands)? = self["commands"] else { return false }
        return !commands.isEmpty
    }
}

struct WirePendingConnection: Decodable {
    let conversation: Conversation
    let isListed: Bool

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: WireKey.self)
        let id: Int64 = try fields.value("pccConnId")
        let connStatus = try fields.sum("pccConnStatus").tag
        let alias: String = try fields.value("localAlias")
        let viaAddress: Bool = try fields.value("viaContactUri")
        let link: InviteLink? = try fields.optional("connLinkInv")
        let isOurs = connStatus == "new" && !viaAddress
        isListed = !["ready", "deleted"].contains(connStatus)
        let name = isOurs ? "Invite link" : viaAddress ? "Request sent" : "Invitation accepted"
        conversation = Conversation(
            ref: .pending(id),
            name: alias.isEmpty ? name : alias,
            status: connStatus == "failed"
                ? .closed("Connection failed")
                : isOurs ? link.map(Conversation.Status.invite) ?? .connecting : .connecting,
            lastActivity: try fields.date("updatedAt"),
            isIncognito: fields.has("customUserProfileId")
        )
    }
}

struct WireContactRequest: Decodable {
    let conversation: Conversation

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: WireKey.self)
        let id: Int64 = try fields.value("contactRequestId")
        let profile: WireProfile = try fields.value("profile")
        conversation = Conversation(
            ref: .request(id), name: profile.name, detail: profile.detail,
            status: .request(.contact(id)), lastActivity: try fields.date("updatedAt"),
            image: ProfileImage(profile.image))
    }
}

struct WireNoteFolder: Decodable {
    let conversation: Conversation

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: WireKey.self)
        conversation = Conversation(
            ref: .notes(try fields.value("noteFolderId")), name: "Notes to self",
            lastActivity: try fields.date("chatTs"), canReact: false)
    }
}

/// `ChatInfo`. Nil for group support chats and kinds newer than this app.
struct WireChatInfo: Decodable {
    let conversation: Conversation?

    init(from decoder: any Decoder) throws {
        let (tag, fields) = try decoder.container(keyedBy: WireKey.self).sum()
        switch tag {
        case "direct":
            let contact: WireContact = try fields.value("contact")
            conversation = contact.isListed ? contact.conversation : nil
        case "group":
            let group: WireGroup = try fields.value("groupInfo")
            conversation = fields.has("groupChatScope") ? nil : group.conversation
        case "contactConnection":
            let pending: WirePendingConnection = try fields.value("contactConnection")
            conversation = pending.isListed ? pending.conversation : nil
        case "contactRequest":
            let request: WireContactRequest = try fields.value("contactRequest")
            conversation = request.conversation
        case "local":
            let notes: WireNoteFolder = try fields.value("noteFolder")
            conversation = notes.conversation
        default:
            conversation = nil
        }
    }
}

/// `ChatItem`. `message` is nil for items that are never shown, such as the chat banner.
struct WireItem: Decodable {
    let id: Int64
    let message: Message?

    private static let settingTags: Set = [
        "rcvChatFeature", "sndChatFeature", "rcvGroupFeature", "sndGroupFeature",
        "rcvChatPreference", "sndChatPreference",
    ]
    private static let callTags: Set = ["rcvCall", "sndCall"]

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: WireKey.self)
        let meta = try fields.nestedContainer(keyedBy: WireKey.self, forKey: "meta")
        id = try meta.value("itemId")
        let (tag, content) = try fields.sum("content")
        guard tag != "chatBanner" else {
            message = nil
            return
        }
        let itemText: String = try meta.value("itemText")
        let written: WireMessageContent? =
            ["sndMsgContent", "rcvMsgContent"].contains(tag) ? try content.value("msgContent") : nil
        let direction: WireDirection = try fields.value("chatDir")
        let file = (try? fields.optional("file", as: WireFile.self))?.file(of: direction)
        let body: Message.Body =
            switch tag {
            case _ where written != nil: written?.body(fileName: file?.name) ?? .text("")
            case _ where Self.settingTags.contains(tag): .setting(itemText)
            case _ where Self.callTags.contains(tag): Self.call(content) ?? .notice(itemText)
            default: .notice(itemText.prefix(1).uppercased() + itemText.dropFirst())
            }
        let status = try meta.sum("itemStatus").tag
        let reactions: Lossy<WireReaction>? = try fields.optional("reactions")
        let isEditable = try written?.canChangeText == true && meta.value("editable")
        let mentions = (try? fields.optional("mentions", as: [String: WireMention].self)) ?? [:]
        let segments: Lossy<WireSegment>? = try? fields.optional("formattedText")
        message = Message(
            id: id,
            body: body,
            isOutgoing: direction.isOutgoing,
            sender: direction.member,
            senderMemberID: direction.memberID,
            senderID: direction.senderID,
            senderImage: direction.senderImage,
            sentAt: try meta.date("itemTs"),
            delivery: direction.isLocal ? nil : Self.delivery(status),
            quote: try fields.optional("quotedItem", as: WireQuote.self)?.quote,
            isUnread: status == "rcvNew",
            isEdited: try meta.value("itemEdited"),
            isDeleted: meta.has("itemDeleted") || tag == "sndDeleted" || tag == "rcvDeleted",
            canDeleteForEveryone: try meta.value("deletable"),
            isEditable: isEditable,
            content: isEditable && written?.type != "text"
                ? try content.value("msgContent") : nil,
            mentionsUser: try meta.optional("userMention") ?? false,
            spans: written.map {
                WireSegment.spans(segments, of: $0.text, mentions: mentions)
            } ?? [],
            mentions: mentions.compactMapValues(\.memberRef?.groupMemberId),
            isForwarded: meta.has("itemForwarded"),
            isShared: meta.has("itemSharedMsgId"),
            reactions: reactions?.elements.map(\.reaction) ?? [],
            file: file,
            preview: written?.image.flatMap(DataURI.contents),
            timer: try meta.optional("itemTimed", as: Timed.self)?.ttl,
            isPrivatelyRouted: try meta.optional("sentViaProxy")
        )
    }

    /// Nil for a state newer than this app.
    private static func call(_ content: WireFields) -> Message.Body? {
        guard let status = try? content.value("status", as: CallRecord.Status.self) else {
            return nil
        }
        return .call(
            CallRecord(status: status, seconds: (try? content.value("duration")) ?? 0))
    }

    private struct Timed: Decodable {
        let ttl: Int
    }

    private static func delivery(_ status: String) -> Message.Delivery? {
        switch status {
        case "sndNew": .sending
        case "sndSent": .sent
        case "sndRcvd": .delivered
        case "sndErrorAuth", "sndError", "sndWarning": .failed
        default: nil
        }
    }
}

/// `CIReactionCount`. Kinds without an emoji are left out.
struct WireReaction: Decodable {
    let reaction: Reaction

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: WireKey.self)
        let kind = try fields.nestedContainer(keyedBy: WireKey.self, forKey: "reaction")
        reaction = Reaction(
            emoji: try kind.value("emoji"), isMine: try fields.value("userReacted"),
            count: try fields.value("totalReacted"))
    }
}

/// `CIFile`.
struct WireFile: Decodable {
    private let fields: Fields
    private let status: String
    private let progress: Double

    private struct Fields: Decodable {
        let fileId: Int64
        let fileName: String
        let fileSize: Int64
        let fileProtocol: String
    }

    private let source: FileSource?
    private let isRefused: Bool

    /// States in which the contents are on this device. A cancelled download keeps its source.
    private static let loaded: Set = [
        "sndStored", "sndTransfer", "sndComplete", "sndCancelled", "sndError", "sndWarning",
        "rcvComplete",
    ]

    init(from decoder: any Decoder) throws {
        fields = try Fields(from: decoder)
        let container = try decoder.container(keyedBy: WireKey.self)
        let (tag, detail) = try container.sum("fileStatus")
        status = tag
        source =
            Self.loaded.contains(tag)
            ? try? container.optional("fileSource", as: FileSource.self) : nil
        isRefused = container.has("fileProhibited")
        let done: Double? = try detail.optional(
            tag == "sndTransfer" ? "sndProgress" : "rcvProgress")
        let total: Double? = try detail.optional(tag == "sndTransfer" ? "sndTotal" : "rcvTotal")
        progress = total.map { $0 > 0 ? min(1, max(0, (done ?? 0) / $0)) : 0 } ?? 0
    }

    func file(of direction: WireDirection) -> MessageFile {
        MessageFile(
            id: fields.fileId, name: fields.fileName, size: fields.fileSize,
            isOutgoing: direction.isOutgoing, transfer: transfer, source: source,
            isRefused: isRefused, isOfferedAgain: status == "rcvAborted")
    }

    private var transfer: MessageFile.Transfer {
        switch status {
        case "sndStored": fields.fileProtocol == "local" ? .done : .waiting
        case "sndTransfer", "rcvTransfer": .moving(progress)
        case "sndComplete", "rcvComplete": .done
        case "sndCancelled", "rcvCancelled": .cancelled
        case "rcvInvitation", "rcvAborted": .offered
        case "rcvAccepted", "sndWarning", "rcvWarning": .waiting
        default: .failed
        }
    }
}

struct WireDirection: Decodable {
    let isOutgoing: Bool
    let isLocal: Bool
    let member: String?
    let memberID: Int64?
    let senderID: String?
    let senderImage: ProfileImage?

    init(from decoder: any Decoder) throws {
        let (tag, fields) = try decoder.container(keyedBy: WireKey.self).sum()
        isOutgoing = ["directSnd", "groupSnd", "localSnd"].contains(tag)
        isLocal = tag == "localSnd" || tag == "localRcv"
        let sender: WireMember? = tag == "groupRcv" ? try fields.value("groupMember") : nil
        member = sender?.memberProfile.name
        memberID = sender?.groupMemberId
        senderID = sender?.memberId
        senderImage = ProfileImage(sender?.memberProfile.image)
    }
}

/// `MsgContent`, the one sum type that keeps its wire form with a `type` field.
struct WireMessageContent: Decodable {
    let type: String
    let text: String
    let duration: Int?
    let image: String?

    private enum CodingKeys: CodingKey {
        case type
        case text
        case duration
        case image
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        type = try fields.decode(String.self, forKey: .type)
        text = try fields.decodeIfPresent(String.self, forKey: .text) ?? ""
        duration = try fields.decodeIfPresent(Int.self, forKey: .duration)
        image = try? fields.decodeIfPresent(String.self, forKey: .image)
    }

    /// Kinds whose text upstream's apps let the user change. They leave out voice messages.
    var canChangeText: Bool { ["text", "image", "video", "file"].contains(type) }

    func body(fileName: String?) -> Message.Body {
        switch type {
        case "image": .attachment(.photo, caption: text)
        case "video": .attachment(.video(seconds: duration ?? 0), caption: text)
        case "voice": .attachment(.voice(seconds: duration ?? 0), caption: text)
        case "file": .attachment(.file(name: fileName ?? ""), caption: text)
        default: .text(text)
        }
    }
}

private struct WireQuote: Decodable {
    let quote: Message.Quote

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: WireKey.self)
        let direction: WireDirection? = try fields.optional("chatDir")
        let content: WireMessageContent = try fields.value("content")
        let segments: Lossy<WireSegment>? = try? fields.optional("formattedText")
        let spans = WireSegment.spans(segments, of: content.text)
        let text =
            switch content.body(fileName: nil) {
            case .attachment(let attachment, caption: ""): attachment.label
            default: spans.isEmpty ? content.text : MessageSpan.covered(spans)
            }
        quote = Message.Quote(
            messageID: try fields.optional("itemId"),
            sender: direction?.isOutgoing == true ? "You" : direction?.member,
            text: text)
    }
}

/// A message together with the chat it belongs to.
public struct ChatEntry: Equatable, Sendable {
    public let conversation: Conversation
    public let itemID: Int64
    public internal(set) var message: Message?

    public init(conversation: Conversation, itemID: Int64, message: Message?) {
        self.conversation = conversation
        self.itemID = itemID
        self.message = message
    }
}

struct WireEntry: Decodable {
    let entry: ChatEntry?

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: WireKey.self)
        let info: WireChatInfo = try fields.value("chatInfo")
        let item: WireItem = try fields.value("chatItem")
        entry = info.conversation.map {
            ChatEntry(conversation: $0, itemID: item.id, message: item.message)
        }
    }
}

/// `Chat`: a conversation with its counters and some of its items, oldest first.
struct WireChat: Decodable {
    let conversation: Conversation?
    let items: [WireItem]

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: WireKey.self)
        let info: WireChatInfo = try fields.value("chatInfo")
        items = try fields.value("chatItems", as: Lossy<WireItem>.self).elements
        let stats = try fields.nestedContainer(keyedBy: WireKey.self, forKey: "chatStats")
        guard var chat = info.conversation else {
            conversation = nil
            return
        }
        chat.unread = try stats.value("unreadCount")
        chat.isMarkedUnread = try stats.value("unreadChat")
        chat.lastItemID = items.map(\.id).max() ?? 0
        if let message = items.last?.message {
            chat.lastActivity = max(chat.lastActivity, message.sentAt)
            if case .setting = message.body {} else { chat.preview = message }
        }
        conversation = chat
    }
}

extension KeyedDecodingContainer<WireKey> {
    func value<Value: Decodable>(_ key: WireKey, as type: Value.Type) throws -> Value {
        try decode(type, forKey: key)
    }

    func optional<Value: Decodable>(_ key: WireKey, as type: Value.Type) throws -> Value? {
        try decodeIfPresent(type, forKey: key)
    }
}
