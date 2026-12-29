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

    case chats(user: Int64)
    case chat(ConversationRef, before: Int64?, count: Int)
    case send(ConversationRef, text: String, quoting: Int64?)
    case deleteMessages(ConversationRef, ids: [Int64], forEveryone: Bool)
    case markRead(ConversationRef)
    case deleteChat(ConversationRef)

    case acceptContact(request: Int64)
    case rejectContact(request: Int64)
    case acceptMemberContact(Int64)

    case showAddress(user: Int64)
    case createAddress(user: Int64)
    case deleteAddress(user: Int64)
    case createInvitation(user: Int64)
    case plan(user: Int64, ConnectLink)
    case connect(user: Int64, InviteLink)
    case prepareContact(user: Int64, InviteLink, JSONValue)
    case prepareGroup(user: Int64, InviteLink, direct: Bool, JSONValue)
    case connectPrepared(ConversationRef)
    case reconnect(user: Int64, contact: Int64)

    case createGroup(user: Int64, name: String)
    case addMember(group: Int64, contact: Int64)
    case members(group: Int64)
    case joinGroup(Int64)
    case leaveGroup(Int64)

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

        case .chats(let user): "/_get chats \(user) pcc=on"
        case .chat(let ref, nil, let count): "/_get chat \(ref.id) count=\(count)"
        case .chat(let ref, let before?, let count):
            "/_get chat \(ref.id) before=\(before) count=\(count)"
        case .send(let ref, let text, let quoting):
            "/_send \(ref.id) live=off ttl=default sign=off json "
                + Self.json([ComposedMessage(quotedItemId: quoting, msgContent: .init(text: text))])
        case .deleteMessages(let ref, let ids, let forEveryone):
            "/_delete item \(ref.id) \(ids.map(String.init).joined(separator: ",")) "
                + (forEveryone ? "broadcast" : "internal")
        case .markRead(let ref): "/_read chat \(ref.id)"
        case .deleteChat(let ref): "/_delete \(ref.id) full notify=on"

        case .acceptContact(let request): "/_accept incognito=off \(request)"
        case .rejectContact(let request): "/_reject \(request)"
        case .acceptMemberContact(let contact): "/_accept member contact @\(contact)"

        case .showAddress(let user): "/_show_address \(user)"
        case .createAddress(let user): "/_address \(user)"
        case .deleteAddress(let user): "/_delete_address \(user)"
        case .createInvitation(let user): "/_connect \(user) incognito=off"
        case .plan(let user, let link): "/_connect plan \(user) \(link.value)"
        case .connect(let user, let link):
            "/_connect \(user) incognito=off \(Self.argument(link))"
        case .prepareContact(let user, let link, let data):
            "/_prepare contact \(user) \(Self.argument(link)) \(Self.json(data))"
        case .prepareGroup(let user, let link, let direct, let data):
            "/_prepare group \(user) \(Self.argument(link)) direct=\(direct ? "on" : "off") "
                + Self.json(data)
        case .connectPrepared(.group(let id)): "/_connect group #\(id) incognito=off"
        case .connectPrepared(let ref): "/_connect contact \(ref.id) incognito=off"
        case .reconnect(let user, let contact):
            "/_connect contact \(user) incognito=off \(contact)"

        case .createGroup(let user, let name):
            "/_group \(user) incognito=off " + Self.json(GroupProfile(displayName: name))
        case .addMember(let group, let contact): "/_add #\(group) \(contact) member"
        case .members(let group): "/_members #\(group)"
        case .joinGroup(let group): "/_join #\(group)"
        case .leaveGroup(let group): "/_leave #\(group)"
        }
    }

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

private struct ComposedMessage: Encodable {
    struct Content: Encodable {
        let type = "text"
        let text: String
    }

    let quotedItemId: Int64?
    let msgContent: Content
    let mentions: [String: Int64] = [:]
}
