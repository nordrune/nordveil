// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

struct DoneReply: WireBody {
    static let tags: Set = [
        "cmdOk", "chatStarted", "chatRunning", "contactDeleted", "contactConnectionDeleted",
        "groupDeletedUser", "contactRequestRejected", "userContactLinkDeleted", "leftMemberUser",
        "sentGroupInvitation", "chatStopped", "userPrivacy", "userProfileUpdated",
        "userProfileNoChange", "contactPrefsUpdated", "contactSwitchStarted",
        "contactRatchetSyncStarted", "chatCleared", "groupLinkDeleted", "membersRoleUser",
        "membersBlockedForAllUser", "userDeletedMembers", "serverOperatorConditions",
    ]
}

struct ActiveUserReply: WireBody {
    static let tags: Set = ["activeUser"]
    let user: WireUser

    var profile: ChatProfile { user.profile }
}

/// `usersList`. Unlike `/u`, it reads the database, so it shows receipt and auto-accept changes.
struct UsersReply: WireBody {
    struct Info: Decodable {
        let user: WireUser
        let unreadCount: Int

        var profile: ChatProfile {
            var profile = user.profile
            profile.unread = unreadCount
            return profile
        }
    }
    static let tags: Set = ["usersList"]
    let users: [Info]
}

struct StoppedReply: WireBody {
    static let tags: Set = ["chatStopped"]
}

struct StartedReply: WireBody {
    static let tags: Set = ["chatStarted", "chatRunning"]
}

struct VersionReply: WireBody {
    static let tags: Set = ["versionInfo"]
    let versionInfo: VersionInfo
}

extension VersionInfo: Decodable {
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: WireKey.self)
        self.init(
            core: try fields.value("version"), simplexmq: try fields.optional("simplexmqVersion"))
    }
}

struct ChatsReply: WireBody {
    static let tags: Set = ["apiChats"]
    let chats: Lossy<WireChat>

    var conversations: [Conversation] { chats.elements.compactMap(\.conversation) }
}

struct ChatReply: WireBody {
    static let tags: Set = ["apiChat", "newPreparedChat"]
    let chat: WireChat
}

struct ItemsReply: WireBody {
    static let tags: Set = ["newChatItems", "chatItemsStatusesUpdated"]
    let chatItems: Lossy<WireEntry>

    var entries: [ChatEntry] { chatItems.elements.compactMap(\.entry) }
}

/// Replies and events that carry one changed message.
struct ItemReply: WireBody {
    static let tags: Set = [
        "chatItemUpdated", "chatItemNotChanged", "chatItemReaction", "rcvFileAccepted",
        "rcvFileCancelled", "sndFileCancelled", "rcvFileAcceptedSndCancelled",
    ]
    /// Nil when the core names no message, as for a file its sender took back.
    let entry: ChatEntry?

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: WireKey.self)
        if fields.has("reaction") {
            let reaction = try fields.nestedContainer(keyedBy: WireKey.self, forKey: "reaction")
            let info: WireChatInfo = try reaction.value("chatInfo")
            let item: WireItem = try reaction.nestedContainer(
                keyedBy: WireKey.self, forKey: "chatReaction"
            ).value("chatItem")
            entry = info.conversation.map {
                ChatEntry(conversation: $0, itemID: item.id, message: item.message)
            }
        } else {
            let item: WireEntry? =
                try fields.optional("chatItem") ?? fields.optional("chatItem_")
            entry = item?.entry
        }
    }
}

struct ItemInfoReply: WireBody {
    static let tags: Set = ["chatItemInfo"]

    struct Version: Decodable {
        let version: MessageInfo.Version

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: WireKey.self)
            version = MessageInfo.Version(
                id: try fields.value("chatItemVersionId"),
                text: try fields.value("msgContent", as: WireMessageContent.self).text,
                date: try fields.date("itemVersionTs"))
        }
    }

    struct MemberStatus: Decodable {
        let member: Int64
        let state: String

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: WireKey.self)
            member = try fields.value("groupMemberId")
            state =
                switch try fields.sum("memberDeliveryStatus").tag {
                case "new": "Sending"
                case "forwarded": "Passed on"
                case "inactive": "Not connected"
                case "sent": "Sent"
                case "rcvd": "Delivered"
                case "warning": "Delayed"
                default: "Not delivered"
                }
        }
    }

    let message: Message?
    let receivedAt: Date?
    let versions: [MessageInfo.Version]
    let members: [MemberStatus]

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: WireKey.self)
        let entry = try fields.nestedContainer(keyedBy: WireKey.self, forKey: "chatItem")
        message = try entry.value("chatItem", as: WireItem.self).message
        let meta = try entry.nestedContainer(keyedBy: WireKey.self, forKey: "chatItem")
            .nestedContainer(keyedBy: WireKey.self, forKey: "meta")
        receivedAt = message?.isOutgoing == false ? try meta.date("createdAt") : nil
        let info = try fields.nestedContainer(keyedBy: WireKey.self, forKey: "chatItemInfo")
        versions = try info.value("itemVersions", as: Lossy<Version>.self).elements.map(\.version)
        members =
            try info.optional("memberDeliveryStatuses", as: Lossy<MemberStatus>.self)?.elements
            ?? []
    }
}

struct ReactionMembersReply: WireBody {
    static let tags: Set = ["reactionMembers"]
    struct Reactor: Decodable {
        let groupMember: WireMember
    }
    let memberReactions: Lossy<Reactor>

    var names: [String] {
        memberReactions.elements.map {
            $0.groupMember.memberCategory == "user" ? "You" : $0.groupMember.memberProfile.name
        }
    }
}

/// A deleted message is either gone or replaced by a marked copy.
public enum MessageRemoval: Equatable, Sendable {
    case gone(ConversationRef, id: Int64)
    case marked(ChatEntry)
}

struct DeletionsReply: WireBody {
    struct Deletion: Decodable {
        let deletedChatItem: WireEntry
        let toChatItem: WireEntry?
    }
    static let tags: Set = ["chatItemsDeleted"]
    let chatItemDeletions: Lossy<Deletion>

    var removals: [MessageRemoval] {
        chatItemDeletions.elements.compactMap { deletion in
            if let marked = deletion.toChatItem?.entry { return .marked(marked) }
            return deletion.deletedChatItem.entry.map { .gone($0.conversation.ref, id: $0.itemID) }
        }
    }
}

struct ContactReply: WireBody {
    static let tags: Set = [
        "acceptingContactRequest", "startedConnectionToContact", "sentInvitationToContact",
        "contactAlreadyExists", "memberContactAccepted", "newMemberContact",
        "newMemberContactSentInv",
    ]
    let contact: WireContact
}

struct AliasReply: WireBody {
    static let tags: Set = ["contactAliasUpdated"]
    let toContact: WireContact
}

struct GroupReply: WireBody {
    static let tags: Set = ["groupCreated", "userAcceptedGroupSent", "startedConnectionToGroup"]
    let groupInfo: WireGroup
}

struct ConnectReply: WireBody {
    static let tags: Set = ["sentConfirmation", "sentInvitation", "contactAlreadyExists"]
    let connection: WirePendingConnection?
    let contact: WireContact?
}

struct InvitationReply: WireBody {
    static let tags: Set = ["invitation"]
    let connection: WirePendingConnection
}

struct ConnectionReply: WireBody {
    static let tags: Set = ["connectionIncognitoUpdated"]
    let toConnection: WirePendingConnection
}

struct AddressReply: WireBody {
    static let tags: Set = ["userContactLink", "userContactLinkUpdated"]
    struct Link: Decodable {
        let connLinkContact: InviteLink
        let shortLinkDataSet: Bool
        let addressSettings: JSONValue
    }
    let contactLink: Link

    var address: ContactAddress {
        let settings = AddressSettings(raw: contactLink.addressSettings)
        return ContactAddress(
            link: contactLink.connLinkContact, settings: settings,
            allowsIncognito: !contactLink.shortLinkDataSet && !settings.isBusiness)
    }
}

struct AddressCreatedReply: WireBody {
    static let tags: Set = ["userContactLinkCreated"]
}

struct MembersReply: WireBody {
    static let tags: Set = ["groupMembers"]
    struct Group: Decodable {
        let members: [WireMember]
    }
    let group: Group
}

/// `connectionPlan`: what the core found behind a link.
struct PlanReply: WireBody {
    static let tags: Set = ["connectionPlan"]
    let offer: Result<ConnectOffer, ChatFailure>

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: WireKey.self)
        let link: InviteLink = try fields.value("connLink")
        let (kind, plan) = try fields.sum("connectionPlan")
        offer =
            switch kind {
            case "invitationLink":
                try Self.contact(link, plan.sum("invitationLinkPlan"), isAddress: false)
            case "contactAddress":
                try Self.contact(link, plan.sum("contactAddressPlan"), isAddress: true)
            case "groupLink": try Self.group(link, plan.sum("groupLinkPlan"))
            case "error": .failure(try plan.value("chatError"))
            default: .failure(.unsupportedLink)
            }
    }

    private static func contact(
        _ link: InviteLink, _ plan: (tag: String, fields: WireFields), isAddress: Bool
    ) throws -> Result<ConnectOffer, ChatFailure> {
        let fields = plan.fields
        let audience: IdentityAudience = isAddress ? .request : .contact
        switch plan.tag {
        case "ok":
            guard let data: JSONValue = try fields.optional("contactSLinkData_") else {
                return .success(
                    ConnectOffer(
                        title: isAddress ? "Contact address" : "One-time invitation",
                        detail: "The link does not say who it belongs to.", audience: audience,
                        step: .connect(link)))
            }
            let profile = try fields.nestedContainer(
                keyedBy: WireKey.self, forKey: "contactSLinkData_"
            ).value("profile", as: WireProfile.self)
            return .success(
                ConnectOffer(
                    title: profile.name, audience: audience, step: .prepareContact(link, data)))
        case "known", "connectingProhibit", "contactViaAddress", "connecting":
            guard
                let contact: WireContact = try fields.optional(
                    plan.tag == "connecting" ? "contact_" : "contact")
            else { return .failure(.alreadyConnected) }
            let chat = contact.conversation
            guard case .contact(let id) = chat.ref, plan.tag == "contactViaAddress" else {
                return .success(
                    ConnectOffer(
                        title: chat.name, detail: "You already have this chat.", step: .open(chat)))
            }
            return .success(
                ConnectOffer(
                    title: chat.name, audience: .request, step: .reconnect(contactID: id)))
        case "connectingConfirmReconnect":
            return .success(
                ConnectOffer(
                    title: "Request already sent", detail: "You can send it again.",
                    audience: audience,
                    step: .connect(link)))
        case "ownLink":
            return .success(
                ConnectOffer(
                    title: "Your own link", detail: "This connects you to yourself.",
                    audience: audience,
                    step: .connect(link)))
        default:
            return .failure(.unsupportedLink)
        }
    }

    private static func group(
        _ link: InviteLink, _ plan: (tag: String, fields: WireFields)
    ) throws -> Result<ConnectOffer, ChatFailure> {
        let fields = plan.fields
        switch plan.tag {
        case "ok":
            guard let data: JSONValue = try fields.optional("groupSLinkData_") else {
                return .success(
                    ConnectOffer(
                        title: "Group link", audience: .group, step: .connect(link)))
            }
            let profile = try fields.nestedContainer(
                keyedBy: WireKey.self, forKey: "groupSLinkData_"
            ).value("groupProfile", as: WireProfile.self)
            let isDirect =
                fields.has("groupSLinkInfo_")
                ? try fields.nestedContainer(keyedBy: WireKey.self, forKey: "groupSLinkInfo_")
                    .value("direct", as: Bool.self) : true
            return .success(
                ConnectOffer(
                    title: profile.name, audience: .group,
                    step: .prepareGroup(link, data, direct: isDirect)))
        case "known", "ownLink", "connectingProhibit":
            guard
                let group: WireGroup = try fields.optional(
                    plan.tag == "connectingProhibit" ? "groupInfo_" : "groupInfo")
            else { return .failure(.alreadyConnected) }
            return .success(
                ConnectOffer(
                    title: group.conversation.name, detail: "You already have this group.",
                    step: .open(group.conversation)))
        case "connectingConfirmReconnect":
            return .success(
                ConnectOffer(
                    title: "Request already sent", detail: "You can send it again.",
                    audience: .group,
                    step: .connect(link)))
        case "noRelays": return .failure(.incompatibleGroupLink)
        default: return .failure(.unsupportedLink)
        }
    }
}
