// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// One event from the core, reduced to the change it makes to the chat list or a thread.
public enum ChatEvent: Equatable, Sendable {
    case newMessages([ChatEntry])
    case updatedMessages([ChatEntry])
    case removedMessages([MessageRemoval])
    /// New name or state of a chat, and the pending connection it replaces.
    case conversation(Conversation, replaces: ConversationRef?)
    /// Something changed that is cheaper to read back than to patch.
    case stale(ConversationRef)
    case call(CallEvent)
    case suspended
    case other

    /// Events this app does not use, and ones it cannot read, become `other`.
    public init(json: Data) {
        self = (try? WireReply.decode(EventReply.self, from: json))?.event ?? .other
    }
}

/// An event with the profile it belongs to. The core reports on all profiles at once.
public struct CoreEvent: Equatable, Sendable {
    public let userID: Int64?
    /// The user muted this profile, or hides it behind a password.
    public let isSilenced: Bool
    public let event: ChatEvent

    public init(userID: Int64?, isSilenced: Bool = false, event: ChatEvent) {
        self.userID = userID
        self.isSilenced = isSilenced
        self.event = event
    }

    public init(json: Data) {
        let reply = try? WireReply.decode(EventReply.self, from: json)
        self.init(
            userID: reply?.userID, isSilenced: reply?.isSilenced ?? false,
            event: reply?.event ?? .other)
    }
}

private struct EventReply: WireBody {
    let userID: Int64?
    let isSilenced: Bool
    let event: ChatEvent

    private enum Shape {
        case newItems
        case updatedItems
        case item
        case deletions
        case contact(WireKey)
        case group(WireKey, connection: WireKey?)
        case contactRequest
        case chatInfo
        case groupItemsDeleted
        case callInvitation
        case callOffer
        case callAnswer
        case callExtraInfo
        case callEnded
        case suspended
    }

    private static let shapes: [String: Shape] = [
        "newChatItems": .newItems,
        "chatItemsStatusesUpdated": .updatedItems,
        "chatItemUpdated": .item,
        "chatItemReaction": .item,
        "rcvFileDescrReady": .item,
        "rcvFileAccepted": .item,
        "rcvFileStart": .item,
        "rcvFileProgressXFTP": .item,
        "rcvFileComplete": .item,
        "rcvFileSndCancelled": .item,
        "rcvFileWarning": .item,
        "rcvFileError": .item,
        "sndFileStart": .item,
        "sndFileProgressXFTP": .item,
        "sndFileComplete": .item,
        "sndFileCompleteXFTP": .item,
        "sndFileRcvCancelled": .item,
        "sndFileWarning": .item,
        "sndFileError": .item,
        "chatItemsDeleted": .deletions,
        "groupChatItemsDeleted": .groupItemsDeleted,
        "contactConnecting": .contact("contact"),
        "contactConnected": .contact("contact"),
        "contactSndReady": .contact("contact"),
        "contactRatchetSync": .contact("contact"),
        "contactDeletedByContact": .contact("contact"),
        "newMemberContactReceivedInv": .contact("contact"),
        "contactUpdated": .contact("toContact"),
        "receivedContactRequest": .contactRequest,
        "chatInfoUpdated": .chatInfo,
        "receivedGroupInvitation": .group("groupInfo", connection: nil),
        "receivedGroupInvitationViaGroup": .group("groupInfo", connection: nil),
        "userAcceptedGroupSent": .group("groupInfo", connection: "hostContact"),
        "groupLinkConnecting": .group("groupInfo", connection: "hostMember"),
        "businessLinkConnecting": .group("groupInfo", connection: "fromContact"),
        "userJoinedGroup": .group("groupInfo", connection: nil),
        "joinedGroupMember": .group("groupInfo", connection: nil),
        "memberAcceptedByOther": .group("groupInfo", connection: nil),
        "memberRole": .group("groupInfo", connection: nil),
        "deletedMember": .group("groupInfo", connection: nil),
        "deletedMemberUser": .group("groupInfo", connection: nil),
        "leftMember": .group("groupInfo", connection: nil),
        "groupDeleted": .group("groupInfo", connection: nil),
        "groupUpdated": .group("toGroup", connection: nil),
        "memberBlockedForAll": .group("groupInfo", connection: nil),
        "groupLinkDataUpdated": .group("groupInfo", connection: nil),
        "callInvitation": .callInvitation,
        "callOffer": .callOffer,
        "callAnswer": .callAnswer,
        "callExtraInfo": .callExtraInfo,
        "callEnded": .callEnded,
        "chatSuspended": .suspended,
    ]

    static let tags: Set<String> = Set(shapes.keys)

    private struct Host: Decodable {
        let contactId: Int64?
        let activeConn: WireConnection?
    }

    /// Calls only need to know whose they are, so nothing else in the contact can hide one.
    private struct Caller: Decodable {
        let contactId: Int64
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: WireKey.self)
        // An invitation is the only event that keeps its profile one level deeper.
        let owner =
            fields.has("callInvitation")
            ? try fields.nestedContainer(keyedBy: WireKey.self, forKey: "callInvitation") : fields
        let user = try? owner.nestedContainer(keyedBy: WireKey.self, forKey: "user")
        userID = try? user?.value("userId")
        isSilenced = user?.isSilencedUser == true
        guard let tag = decoder.codingPath.last?.stringValue, let shape = Self.shapes[tag] else {
            event = .other
            return
        }
        switch shape {
        case .newItems:
            event = .newMessages(try ItemsReply(from: decoder).entries)
        case .updatedItems:
            event = .updatedMessages(try ItemsReply(from: decoder).entries)
        case .item:
            event = try ItemReply(from: decoder).entry.map { .updatedMessages([$0]) } ?? .other
        case .deletions:
            event = .removedMessages(try DeletionsReply(from: decoder).removals)
        case .contact(let key):
            let contact: WireContact = try fields.value(key)
            event =
                contact.isListed
                ? .conversation(contact.conversation, replaces: contact.connection?.ref) : .other
        case .group(let key, let connection):
            let group: WireGroup = try fields.value(key)
            let host: Host? = try connection.flatMap { try fields.optional($0) }
            let replaced =
                tag == "businessLinkConnecting"
                ? host?.contactId.map(ConversationRef.contact) : host?.activeConn?.ref
            // Names nobody's messages, so the chat has to be read again.
            let losesMessages = try fields.optional("withMessages") == true
            event =
                losesMessages
                ? .stale(group.conversation.ref)
                : .conversation(group.conversation, replaces: replaced)
        case .contactRequest:
            if let chat: WireChat = try fields.optional("chat_") {
                event = chat.conversation.map { .conversation($0, replaces: nil) } ?? .other
            } else {
                let request: WireContactRequest = try fields.value("contactRequest")
                event = .conversation(request.conversation, replaces: nil)
            }
        case .chatInfo:
            let info: WireChatInfo = try fields.value("chatInfo")
            event = info.conversation.map { .conversation($0, replaces: nil) } ?? .other
        case .groupItemsDeleted:
            let group: WireGroup = try fields.value("groupInfo")
            event = .stale(group.conversation.ref)
        case .callInvitation:
            event = .call(.invitation(try fields.value("callInvitation")))
        case .callOffer:
            event = .call(
                .offer(
                    contact: try Self.caller(fields), try fields.value("offer"),
                    key: try fields.optional("sharedKey")))
        case .callAnswer:
            event = .call(.answer(contact: try Self.caller(fields), try fields.value("answer")))
        case .callExtraInfo:
            event = .call(.extra(contact: try Self.caller(fields), try fields.value("extraInfo")))
        case .callEnded:
            event = .call(.ended(contact: try Self.caller(fields)))
        case .suspended:
            event = .suspended
        }
    }

    private static func caller(_ fields: WireFields) throws -> Int64 {
        try fields.value("contact", as: Caller.self).contactId
    }
}
