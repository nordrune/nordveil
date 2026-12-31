// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// Address of a chat inside the core, in the core's own `<type><id>` notation.
public enum ConversationRef: Hashable, Sendable {
    case contact(Int64)
    case group(Int64)
    /// A connection that has no contact yet, such as an unused invite link.
    case pending(Int64)
    /// A contact request that the core stores without a contact.
    case request(Int64)
    /// The user's own notes. They never leave the device.
    case notes(Int64)

    public var id: String {
        switch self {
        case .contact(let id): "@\(id)"
        case .group(let id): "#\(id)"
        case .pending(let id): ":\(id)"
        case .request(let id): "<@\(id)"
        case .notes(let id): "*\(id)"
        }
    }

    public var isNotes: Bool {
        if case .notes = self { true } else { false }
    }

    /// False for connections that have no messages yet.
    public var hasMessages: Bool {
        switch self {
        case .contact, .group, .notes: true
        case .pending, .request: false
        }
    }
}

public struct InviteLink: Hashable, Sendable {
    public let full: String
    public let short: String?

    public init(full: String, short: String?) {
        self.full = full
        self.short = short
    }

    /// What to show, share, and encode. The short link carries the same invitation.
    public var shareable: String {
        if let short { return short }
        guard full.hasPrefix("simplex:/") else { return full }
        return "https://simplex.chat/" + full.dropFirst("simplex:/".count)
    }
}

public struct Conversation: Identifiable, Equatable, Sendable {
    public enum Request: Equatable, Sendable {
        /// Someone used our address. Carries the core's contact request ID.
        case contact(Int64)
        /// A group member asks for a direct chat.
        case member
        case group
    }

    public enum Status: Equatable, Sendable {
        case ready
        case connecting
        case request(Request)
        /// Our own one-time link, still unused.
        case invite(InviteLink)
        /// Opened from a link, but the connection has not started.
        case prepared
        /// A direct chat with a group member who has not been told about it yet.
        case unsentInvite
        /// We can read but not write.
        case readOnly
        case closed(String)
    }

    public let ref: ConversationRef
    public var name: String
    public var detail: String?
    public var status: Status
    public var lastActivity: Date
    public var unread: Int
    public var preview: Message?
    /// Newest item the core reported for this chat, visible or not. Items up to it are counted.
    public var lastItemID: Int64
    public var group: GroupAccess?
    /// The other side knows us by a random name.
    public var isIncognito: Bool
    /// The record a mute changes. Nil where the core has none.
    public var settings: ChatSettings?
    /// The user put the chat aside as unread. Reading its messages does not clear it in the core.
    public var isMarkedUnread: Bool
    public var canReact: Bool
    public var canSendFiles: Bool
    public var canSendVoice: Bool
    /// Both sides allow calls. Only a contact can be called.
    public var canCall: Bool
    public var canResumeCalls: Bool
    public var image: ProfileImage?
    public var tags: [ChatTag.ID]
    /// The user compared the security code.
    public var isVerified: Bool
    /// A bot, or a group with one, so `/words` are commands.
    public var hasCommands: Bool

    public init(
        ref: ConversationRef,
        name: String,
        detail: String? = nil,
        status: Status = .ready,
        lastActivity: Date = .distantPast,
        unread: Int = 0,
        preview: Message? = nil,
        lastItemID: Int64 = 0,
        group: GroupAccess? = nil,
        isIncognito: Bool = false,
        settings: ChatSettings? = nil,
        isMarkedUnread: Bool = false,
        canReact: Bool = true,
        canSendFiles: Bool = true,
        canSendVoice: Bool = true,
        canCall: Bool = true,
        canResumeCalls: Bool = false,
        image: ProfileImage? = nil,
        tags: [ChatTag.ID] = [],
        isVerified: Bool = false,
        hasCommands: Bool = false
    ) {
        self.ref = ref
        self.name = name
        self.detail = detail
        self.status = status
        self.lastActivity = lastActivity
        self.unread = unread
        self.preview = preview
        self.lastItemID = lastItemID
        self.group = group
        self.isIncognito = isIncognito
        self.settings = settings
        self.isMarkedUnread = isMarkedUnread
        self.canReact = canReact
        self.canSendFiles = canSendFiles
        self.canSendVoice = canSendVoice
        self.canCall = canCall
        self.canResumeCalls = canResumeCalls
        self.image = image
        self.tags = tags
        self.isVerified = isVerified
        self.hasCommands = hasCommands
    }

    public var id: String { ref.id }
    public var canSend: Bool { status == .ready }
    /// Nil for groups, notes, and links, because the core only knows calls between two people.
    public var callPeer: CallPeer? {
        guard case .contact(let id) = ref else { return nil }
        return CallPeer(contactID: id, name: name, image: image, canResume: canResumeCalls)
    }
    var isClosed: Bool { if case .closed = status { true } else { false } }
    public var isMuted: Bool { settings?.alerts == ChatSettings.Alerts.none }
    public var isUnread: Bool { unread > 0 || isMarkedUnread }
    public var isChannel: Bool { group?.usesRelays == true }
    /// An owner writes in the name of the channel. Everyone else writes as a member.
    var sendsAsGroup: Bool { isChannel && group?.role == .owner }

    public var pendingRequest: Request? {
        if case .request(let request) = status { request } else { nil }
    }

    /// True while the user can still choose which name the other side gets.
    public var canChooseIdentity: Bool {
        switch status {
        case .request(.contact), .prepared: true
        default: false
        }
    }

    /// One line for the list: the last message, or what the chat is waiting for.
    public var summary: String {
        switch status {
        case .request(.contact): "Wants to connect"
        case .request(.member): "Wants a direct chat"
        case .request(.group): "Group invitation"
        case .invite: "One-time link, not used yet"
        case .prepared, .unsentInvite: "Not connected yet"
        case .connecting: preview?.summary ?? "Connecting"
        case .closed(let reason): preview?.summary ?? reason
        case .ready, .readOnly:
            preview?.summary ?? (ref.isNotes ? "Only on this device" : "No messages yet")
        }
    }

    /// Whether `summary` shows what someone wrote.
    public var summaryQuotesMessage: Bool {
        switch status {
        case .request, .invite, .prepared, .unsentInvite: false
        case .ready, .readOnly, .connecting, .closed: preview != nil
        }
    }

    /// Takes the names and state of `info`, which carries no messages, and keeps our counters.
    public func updated(from info: Conversation) -> Conversation {
        var next = info
        next.unread = unread
        next.isMarkedUnread = isMarkedUnread
        next.preview = preview
        next.lastItemID = lastItemID
        next.lastActivity = max(lastActivity, info.lastActivity)
        return next
    }
}

/// What the local user may do in a group. The core has the final say on all of it.
public struct GroupAccess: Equatable, Sendable {
    public let role: GroupRole
    /// We are a member now, and not waiting for approval.
    public let isActive: Bool
    public let isIncognito: Bool
    /// A channel, where servers pass on the messages and only its owner manages members.
    public let usesRelays: Bool
    /// The core refuses to delete a group while we are an ordinary member of it.
    public let mustLeaveBeforeDelete: Bool
    public let memberCount: Int
    /// Our own `GroupMember.memberID`.
    public let memberID: String?

    public init(
        role: GroupRole, isActive: Bool = true, isIncognito: Bool = false, usesRelays: Bool = false,
        mustLeaveBeforeDelete: Bool, memberCount: Int, memberID: String? = nil
    ) {
        self.role = role
        self.isActive = isActive
        self.isIncognito = isIncognito
        self.usesRelays = usesRelays
        self.mustLeaveBeforeDelete = mustLeaveBeforeDelete
        self.memberCount = memberCount
        self.memberID = memberID
    }

    private var isAdmin: Bool { isActive && role >= .admin }

    /// Name, description, and preferences. An admin is not enough.
    public var canEdit: Bool { isActive && role == .owner }
    public var canManageLink: Bool { isAdmin && !usesRelays }
    /// The link of a channel is fixed. The owner can only give it away.
    public var ownsChannel: Bool { isActive && usesRelays && role == .owner }
    /// Contacts know our real name, so the core refuses to bring them where we are incognito.
    public var canInvite: Bool { isAdmin && !usesRelays && !isIncognito }

    public func canRemove(_ member: GroupMember) -> Bool {
        isAdmin && role >= member.role && member.role != .relay && managesMembers
            && (member.isCurrent || member.isInvited)
    }

    public func assignableRoles(for member: GroupMember) -> [GroupRole] {
        guard canRemove(member) else { return [] }
        return usesRelays
            ? [.observer, .member, .moderator] : GroupRole.assignable.filter { $0 <= role }
    }

    public func canBlock(_ member: GroupMember) -> Bool {
        isActive && role >= .moderator && member.role < .moderator && member.role != .relay
            && member.isCurrent
    }

    /// The core tells every member that the group is gone when any owner deletes it, also while there
    /// are other owners.
    public var deletesForEveryone: Bool { isActive && role == .owner }

    private var managesMembers: Bool { !usesRelays || role == .owner }
}

public struct GroupMember: Identifiable, Equatable, Sendable {
    public let id: Int64
    public let name: String
    /// What the member is called for everyone. `name` can be our own word for a contact.
    public let displayName: String
    public let role: GroupRole
    public let contactID: Int64?
    public let isCurrent: Bool
    public let isInvited: Bool
    /// Blocked for everyone by an admin or moderator.
    public let isBlocked: Bool
    public let image: ProfileImage?
    /// The same as `Message.senderID`.
    public let memberID: String?

    public init(
        id: Int64, name: String, role: GroupRole, contactID: Int64?, isCurrent: Bool,
        isInvited: Bool, isBlocked: Bool = false, image: ProfileImage? = nil,
        memberID: String? = nil, displayName: String? = nil
    ) {
        self.id = id
        self.name = name
        self.displayName = displayName ?? name
        self.role = role
        self.contactID = contactID
        self.isCurrent = isCurrent
        self.isInvited = isInvited
        self.isBlocked = isBlocked
        self.image = image
        self.memberID = memberID
    }
}

/// Order and grouping of the conversation list.
public enum ChatList {
    public struct Sections: Equatable, Sendable {
        public let requests: [Conversation]
        public let chats: [Conversation]
    }

    public enum Filter: Hashable, Sendable {
        case all
        case unread
        case direct
        case groups
        case tag(ChatTag.ID)

        /// The ones that are always there.
        public static let fixed: [Filter] = [.all, .unread, .direct, .groups]

        public func title(among tags: [ChatTag]) -> String {
            switch self {
            case .all: "All"
            case .unread: "Unread"
            case .direct: "Direct"
            case .groups: "Groups"
            case .tag(let id): tags.first { $0.id == id }?.title ?? ""
            }
        }

        public var emptyTitle: String {
            switch self {
            case .all: "No chats"
            case .unread: "No unread chats"
            case .direct: "No direct chats"
            case .groups: "No groups"
            case .tag: "No chats with this tag"
            }
        }

        func accepts(_ chat: Conversation) -> Bool {
            switch (self, chat.ref) {
            case (.all, _): true
            case (.unread, _): chat.isUnread || chat.pendingRequest != nil
            case (.direct, .contact), (.direct, .pending), (.direct, .request): true
            case (.groups, .group): true
            case (.tag(let id), _): chat.tags.contains(id)
            case (.direct, _), (.groups, _): false
            }
        }
    }

    public static func sections(
        _ all: [Conversation], matching query: String, filter: Filter = .all,
        searchesMessages: Bool = true
    ) -> Sections {
        let words = query.split(whereSeparator: \.isWhitespace)
        let shown = all.filter { chat in
            filter.accepts(chat)
                && words.allSatisfy { word in
                    chat.name.localizedStandardContains(word)
                        || chat.detail?.localizedStandardContains(word) == true
                        || searchesMessages
                            && chat.preview?.summary.localizedStandardContains(word) == true
                }
        }
        return Sections(
            requests: shown.filter { $0.pendingRequest != nil },
            chats: shown.filter { $0.pendingRequest == nil }
        )
    }

    /// Everyone the user is connected to, by name.
    public static func contacts(_ all: [Conversation], matching query: String) -> [Conversation] {
        let direct = all.filter {
            if case .contact = $0.ref { $0.status == .ready } else { false }
        }
        return sections(direct, matching: query, searchesMessages: false).chats
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Why the list has nothing to show.
    public enum Gap: Equatable, Sendable {
        /// Only the notes, which are always there.
        case noChats
        case noMatch
        case nothing(Filter)
    }

    public static func gap(
        in all: [Conversation], showing sections: Sections, query: String, filter: Filter
    ) -> Gap? {
        let isSearching = !query.allSatisfy(\.isWhitespace)
        let isEmpty = sections.requests.isEmpty && sections.chats.isEmpty
        if isSearching { return isEmpty ? .noMatch : nil }
        if filter != .all { return isEmpty ? .nothing(filter) : nil }
        return all.allSatisfy(\.ref.isNotes) ? .noChats : nil
    }

    public static func sorted(_ all: [Conversation]) -> [Conversation] {
        all.sorted { ($0.lastActivity, $0.id) > ($1.lastActivity, $1.id) }
    }
}
