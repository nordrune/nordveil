// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

// Replies about connections, servers, and local data.

struct SubscriptionsReply: WireBody {
    static let tags: Set = ["agentSubsTotal"]
    let subsTotal: WireSubscriptions
    let hasSession: Bool

    var subscriptions: Subscriptions { subsTotal.value(hasSession: hasSession) }
}

/// `SMPServerSubs`.
struct WireSubscriptions: Decodable {
    let ssActive: Int
    let ssPending: Int

    func value(hasSession: Bool) -> Subscriptions {
        Subscriptions(active: ssActive, pending: ssPending, hasSession: hasSession)
    }
}

struct ServerStatsReply: WireBody {
    static let tags: Set = ["agentServersSummary"]
    let stats: ServerStats

    private struct Sessions: Decodable {
        let ssConnected: Int
        var isConnected: Bool { ssConnected > 0 }
    }

    private struct Server: Decodable {
        let smpServer: String?
        let xftpServer: String?
        let sessions: Sessions?
        let subs: WireSubscriptions?

        var server: ServerStats.Server {
            let isConnected = sessions?.isConnected ?? false
            return ServerStats.Server(
                address: smpServer ?? xftpServer ?? "", isConnected: isConnected,
                subscriptions: subs?.value(hasSession: isConnected))
        }
    }

    private struct Messages: Decodable {
        struct Totals: Decodable {
            let sessions: Sessions
            let subs: WireSubscriptions
            let stats: Counters
        }
        struct Counters: Decodable {
            let _sentDirect: Int
            let _sentViaProxy: Int
            let _recvMsgs: Int
        }
        let smpTotals: Totals
        let currentlyUsedSMPServers: Lossy<Server>
        let previouslyUsedSMPServers: Lossy<Server>
        let onlyProxiedSMPServers: Lossy<Server>

        var messages: ServerStats.Messages {
            ServerStats.Messages(
                sent: smpTotals.stats._sentDirect + smpTotals.stats._sentViaProxy,
                sentPrivately: smpTotals.stats._sentViaProxy,
                received: smpTotals.stats._recvMsgs,
                subscriptions: smpTotals.subs.value(hasSession: smpTotals.sessions.isConnected),
                connected: ServerStatsReply.sorted(currentlyUsedSMPServers),
                earlier: ServerStatsReply.sorted(previouslyUsedSMPServers),
                proxied: ServerStatsReply.sorted(onlyProxiedSMPServers))
        }
    }

    private struct Files: Decodable {
        struct Totals: Decodable {
            let stats: Counters
        }
        /// Sizes in kilobytes.
        struct Counters: Decodable {
            let _uploadsSize: Int64
            let _downloadsSize: Int64
        }
        let xftpTotals: Totals
        let currentlyUsedXFTPServers: Lossy<Server>
        let previouslyUsedXFTPServers: Lossy<Server>

        var files: ServerStats.Files {
            ServerStats.Files(
                uploaded: xftpTotals.stats._uploadsSize * 1_024,
                downloaded: xftpTotals.stats._downloadsSize * 1_024,
                connected: ServerStatsReply.sorted(currentlyUsedXFTPServers),
                earlier: ServerStatsReply.sorted(previouslyUsedXFTPServers))
        }
    }

    /// The ones this device listens on first.
    private static func sorted(_ servers: Lossy<Server>) -> [ServerStats.Server] {
        servers.elements.map(\.server).sorted {
            ($0.subscriptions == nil ? 1 : 0, $0.name) < ($1.subscriptions == nil ? 1 : 0, $1.name)
        }
    }

    init(from decoder: any Decoder) throws {
        let summary = try decoder.container(keyedBy: WireKey.self)
            .nestedContainer(keyedBy: WireKey.self, forKey: "serversSummary")
        func scope(_ smp: WireKey, _ xftp: WireKey) throws -> ServerStats.Scope {
            ServerStats.Scope(
                messages: try summary.value(smp, as: Messages.self).messages,
                files: try summary.value(xftp, as: Files.self).files)
        }
        stats = ServerStats(
            since: try summary.date("statsStartedAt"),
            profile: try scope("currentUserSMP", "currentUserXFTP"),
            everyone: try scope("allUsersSMP", "allUsersXFTP"))
    }
}

/// `chatItemTTL` of a profile, where zero and nothing both mean forever.
struct RetentionReply: WireBody {
    static let tags: Set = ["chatItemTTL"]
    let chatItemTTL: Int?
}

struct WireTag: Decodable {
    let chatTagId: Int64
    let chatTagText: String
    let chatTagEmoji: String?

    var tag: ChatTag { ChatTag(id: chatTagId, emoji: chatTagEmoji, text: chatTagText) }
}

struct TagsReply: WireBody {
    static let tags: Set = ["chatTags", "tagsUpdated"]
    let userTags: [WireTag]
    /// The tags of the chat that was changed.
    let chatTags: [Int64]?
}

/// `GroupRelay`.
struct WireRelay: Decodable {
    struct Relay: Decodable {
        struct Profile: Decodable {
            let displayName: String
        }
        let address: String
        let relayProfile: Profile
    }
    let groupRelayId: Int64
    let userChatRelay: Relay
    let relayStatus: String

    var relay: ChannelRelay {
        let state: ChannelRelay.State =
            switch relayStatus {
            case "active": .active
            case "inactive", "rejected": .failed
            default: .connecting
            }
        return ChannelRelay(
            id: groupRelayId, name: userChatRelay.relayProfile.displayName, state: state)
    }
}

struct RelaysReply: WireBody {
    static let tags: Set = ["groupRelays"]
    let groupRelays: [WireRelay]
}

/// `/_public group`. The core deletes the channel again when a relay refuses it.
struct ChannelReply: WireBody {
    static let tags: Set = ["publicGroupCreated", "publicGroupCreationFailed"]
    let channel: Result<NewChannel, ChatFailure>

    private struct Refusal: Decodable {
        let relay: WireRelay.Relay
        let isRefused: Bool

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: WireKey.self)
            relay = try fields.value("relay")
            isRefused = fields.has("relayError")
        }
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: WireKey.self)
        if let results: [Refusal] = try fields.optional("addRelayResults") {
            channel = .failure(
                .relaysRefused(results.filter(\.isRefused).map(\.relay.relayProfile.displayName)))
            return
        }
        channel = .success(
            NewChannel(
                conversation: try fields.value("groupInfo", as: WireGroup.self).conversation,
                link: try fields.value("groupLink", as: GroupLinkReply.Link.self).link,
                relays: try fields.value("groupRelays", as: [WireRelay].self).map(\.relay)))
    }
}
