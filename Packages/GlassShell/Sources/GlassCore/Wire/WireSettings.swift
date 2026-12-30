// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

// Replies behind the settings and info screens.

/// `contactInfo`. The random name comes only when this contact knows us by one.
struct ContactInfoReply: WireBody {
    static let tags: Set = ["contactInfo"]
    let user: WireUser?
    let contact: WireContact
    let customUserProfile: WireProfile?
    let encryption: ContactDetails.Encryption
    let route: ContactDetails.Route?

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: WireKey.self)
        user = try? fields.value("user")
        contact = try fields.value("contact")
        customUserProfile = try fields.optional("customUserProfile")
        let stats: Stats? = try fields.optional("connectionStats_")
        route = stats?.route
        encryption =
            if let stats, stats.ratchetSyncSupported {
                switch stats.ratchetSyncState {
                case "allowed", "required": .needsSync
                case "started", "agreed": .syncing
                default: .fine
                }
            } else {
                .unavailable
            }
    }

    private struct Stats: Decodable {
        let ratchetSyncState: String
        let ratchetSyncSupported: Bool
        let route: ContactDetails.Route

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: WireKey.self)
            ratchetSyncState = try fields.value("ratchetSyncState")
            ratchetSyncSupported = try fields.value("ratchetSyncSupported")
            let state: ContactDetails.Route.State =
                switch fields.has("subStatus") ? try fields.sum("subStatus").tag : "" {
                case "active": .connected
                case "pending": .connecting
                case "removed": .failed
                default: .unknown
                }
            route = ContactDetails.Route(
                state: state, receiving: Self.hosts(fields, "rcvQueuesInfo", "rcvServer"),
                sending: Self.hosts(fields, "sndQueuesInfo", "sndServer"))
        }

        /// More than one while the connection moves to another server.
        private static func hosts(
            _ fields: WireFields, _ queues: WireKey, _ server: String
        ) -> [String] {
            let records = (try? fields.value(queues, as: [JSONValue].self)) ?? []
            return records.compactMap { $0[server]?.string }
                .compactMap { ServerAddress($0)?.name }
        }
    }

    func details(of profile: ChatProfile) -> ContactDetails {
        ContactDetails(
            name: contact.profile.displayName, fullName: contact.profile.fullName,
            bio: contact.profile.shortDescr ?? "", alias: contact.profile.localAlias ?? "",
            identity: customUserProfile.map { .incognito($0.displayName) }
                ?? .profile(profile.displayName),
            isConnected: contact.conversation.status == .ready,
            isVerified: contact.connection?.isVerified ?? false, encryption: encryption,
            settings: contact.settings, preferences: contact.preferences,
            defaults: profile.preferences, image: contact.conversation.image,
            isQuantumResistant: contact.connection?.isQuantumResistant ?? false, route: route,
            retention: contact.retention)
    }
}

struct SecurityCodeReply: WireBody {
    static let tags: Set = ["contactCode"]
    let connectionCode: String
}

struct VerifiedReply: WireBody {
    static let tags: Set = ["connectionVerified"]
    let verified: Bool
}

struct GroupInfoReply: WireBody {
    static let tags: Set = ["groupInfo"]
    let groupInfo: WireGroup

    var details: GroupDetails {
        let name = groupInfo.membership.memberProfile.displayName
        return GroupDetails(
            names: ProfileNames(
                displayName: groupInfo.record["displayName", default: ""],
                fullName: groupInfo.record["fullName", default: ""],
                bio: groupInfo.record["shortDescr", default: ""]),
            identity: groupInfo.access.isIncognito ? .incognito(name) : .profile(name),
            access: groupInfo.access, settings: groupInfo.settings,
            preferences: groupInfo.preferences, image: groupInfo.conversation.image,
            retention: groupInfo.retention)
    }
}

struct GroupUpdatedReply: WireBody {
    static let tags: Set = ["groupUpdated"]
    let toGroup: WireGroup
}

struct GroupLinkReply: WireBody {
    static let tags: Set = ["groupLink", "groupLinkCreated"]
    struct Link: Decodable {
        let connLinkContact: InviteLink
        let acceptMemberRole: String

        var link: GroupLink {
            GroupLink(
                link: connLinkContact, role: GroupRole(rawValue: acceptMemberRole) ?? .member)
        }
    }
    let groupLink: Link

    var link: GroupLink { groupLink.link }
}

struct NetworkReply: WireBody {
    static let tags: Set = ["networkConfig"]
    let networkConfig: JSONValue
}

/// The whole record, because saving replaces all of it.
struct AppSettingsReply: WireBody {
    static let tags: Set = ["appSettings"]
    let appSettings: JSONValue
}

struct OperatorsReply: WireBody {
    static let tags: Set = ["serverOperatorConditions"]
    struct Conditions: Decodable {
        let serverOperators: [JSONValue]
    }
    let conditions: Conditions
}

struct ServersReply: WireBody {
    static let tags: Set = ["userServers"]
    let userServers: [JSONValue]
}

struct ServersValidationReply: WireBody {
    static let tags: Set = ["userServersValidation"]
    let serverErrors: [WireServerError]
}

/// `UserServersError`. Some name another profile, which this app says without naming it.
struct WireServerError: Decodable {
    let message: String

    init(from decoder: any Decoder) throws {
        let (tag, fields) = try decoder.container(keyedBy: WireKey.self).sum()
        let kind =
            (try? fields.value("protocol", as: String.self)) == "xftp" ? "file" : "message"
        let problem =
            switch tag {
            case "noServers": "No \(kind) servers are on."
            case "storageMissing":
                kind == "file"
                    ? "No server is left to send files." : "No server is left to receive messages."
            case "proxyMissing":
                kind == "file"
                    ? "No server is left to receive files."
                    : "No server is left for private routing."
            case "duplicateServer":
                "Two servers use \((try? fields.value("duplicateHost")) ?? "the same host")."
            case "tooManyHosts": "A server has more than two host names."
            default: "The core refused the servers (\(tag))."
            }
        message = fields.has("user") ? "In another profile: " + problem : problem
    }
}

struct ServerTestReply: WireBody {
    static let tags: Set = ["serverTestResult"]
    let result: ServerTest

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: WireKey.self)
        guard fields.has("testFailure") else {
            result = .passed
            return
        }
        let failure = try fields.nestedContainer(keyedBy: WireKey.self, forKey: "testFailure")
        let step: String = try failure.value("testStep")
        let (tag, detail) = try failure.sum("testError")
        let needsPassword =
            (try? detail.sum("smpErr").tag) == "AUTH" || (try? detail.sum("xftpErr").tag) == "AUTH"
        let reason =
            needsPassword
            ? "The server needs a password." : ChatFailure.agent(tag, detail).message
        result = .failed("Step “\(Self.name(of: step))” failed. \(reason)")
    }

    /// `createQueue` to `create queue`.
    private static func name(of step: String) -> String {
        step.reduce(into: "") { $0 += $1.isUppercase ? " " + $1.lowercased() : String($1) }
    }
}

struct ArchiveReply: WireBody {
    static let tags: Set = ["archiveExported", "archiveImported"]
    /// One for each file the core could not copy. They name paths, so only their number is used.
    let archiveErrors: [JSONValue]
}

/// `/sql`, with the column names first when there are rows.
struct RowsReply: WireBody {
    static let tags: Set = ["sQLResult"]
    let rows: [String]

    func passes(_ check: DatabaseCheck) -> Bool {
        switch check {
        case .pages: rows.isEmpty
        case .structure: rows.last == "ok"
        }
    }
}
