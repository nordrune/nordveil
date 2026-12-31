// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// Why the core refused a command, reduced to what the user can act on.
///
/// Core errors can embed whole contacts and groups. Only their case names are kept here.
public enum ChatFailure: Error, Equatable, Sendable {
    case noActiveUser
    case nameTaken
    case invalidName(suggestion: String)
    case invalidLink
    case unsupportedLink
    /// The other side deleted the link, or a one-time link was already used.
    case linkGone
    case alreadyConnected
    case noAddress
    case noGroupLink
    case notFound
    /// The address shows the user's profile, so an answer cannot hide it.
    case incognitoNotAllowed
    /// A one-time link that someone has opened, or a chat that has started.
    case identityIsFixed
    case incognitoCannotInvite
    case roleTooLow
    /// The connection is not in a state where the core does this.
    case notPossibleNow
    case invalidServers(String)
    /// Servers the user never chose. They would see the IP address.
    case unknownFileServers([String])
    /// The sender took the file back, or a server no longer has it.
    case fileGone
    case fileTooLarge
    case unreadableFile
    /// The user deleted the files of this device. The message still names it.
    case fileRemoved
    /// The share extension left nothing, or it was too long ago.
    case shareGone
    /// No relay is on, and a channel needs one.
    case noRelays
    /// Names of the relays that did not take the channel.
    case relaysRefused([String])
    case featureNotAllowed
    case tooManyReactions
    case network
    /// The database does not open with this passphrase. A damaged one looks the same.
    case wrongPassphrase
    case damagedBackup
    /// Made by a later version of the core.
    case newerBackup
    /// It opens, but there is no profile in it.
    case emptyBackup
    /// The chats were sent to another iPhone, and nobody has said yet whether they arrived.
    case moveUnconfirmed
    case incompatibleGroupLink
    case other(String)
    case unexpectedReply(String)
    case unreadableReply

    public var message: String {
        switch self {
        case .noActiveUser: "Create a profile first."
        case .nameTaken: "You already have a profile with this name."
        case .invalidName(let suggestion):
            suggestion.isEmpty
                ? "This name has characters that are not allowed."
                : "This name has characters that are not allowed. Try “\(suggestion)”."
        case .invalidLink: "This is not a valid connection link."
        case .unsupportedLink: "This link needs a newer version of the app."
        case .linkGone: "This link was removed, or it was a one-time link that is already used."
        case .alreadyConnected: "You are already connected through this link."
        case .noAddress: "You have no address yet."
        case .noGroupLink: "This group has no link yet."
        case .notFound: "This chat no longer exists."
        case .incognitoNotAllowed:
            "Your address already shows your profile, so you cannot answer incognito. "
                + "To stay unknown, share an incognito one-time link instead."
        case .identityIsFixed: "Someone already used this link, so the name cannot change."
        case .incognitoCannotInvite:
            "Contacts who know your name cannot be invited where you are incognito."
        case .roleTooLow: "Your role in this group does not allow this."
        case .notPossibleNow: "This is not possible right now. Try again when you are connected."
        case .invalidServers(let problems): problems
        case .unknownFileServers(let hosts):
            "The file is on servers you do not use: \(hosts.formatted())."
        case .fileGone: "The sender deleted this file, or it has expired."
        case .fileTooLarge: "This file is too large. The limit is 1 GB."
        case .unreadableFile: "This file is damaged or has an unknown format."
        case .fileRemoved: "This file is no longer on this device."
        case .shareGone: "It is no longer here. Share it again."
        case .noRelays: "Turn on a server operator first. A channel needs its relays."
        case .relaysRefused(let names):
            "These relays did not accept the channel: \(names.formatted())."
        case .featureNotAllowed: "The settings of this chat do not allow this."
        case .tooManyReactions: "You can add up to three reactions to a message."
        case .network: "The server did not answer. Check your connection and try again."
        case .wrongPassphrase:
            "This is not the passphrase of the backup, or the backup is damaged. Nothing was changed."
        case .damagedBackup:
            "This file is not a backup, or it is damaged. Nothing was changed."
        case .newerBackup: "This backup needs a newer version of the app. Nothing was changed."
        case .emptyBackup: "There is no profile in this backup. Nothing was changed."
        case .moveUnconfirmed: "Your chats were sent to another iPhone. Finish that first."
        case .incompatibleGroupLink: "This group cannot be joined right now."
        case .other(let path): "The core reported an error (\(path))."
        case .unexpectedReply(let tag): "The core sent an unexpected reply (\(tag))."
        case .unreadableReply: "The core sent a reply this version cannot read."
        }
    }
}

extension ChatFailure: Decodable {
    public init(from decoder: any Decoder) throws {
        let (kind, fields) = try decoder.container(keyedBy: WireKey.self).sum()
        switch kind {
        case "error":
            let (tag, detail) = try fields.sum("errorType")
            self = Self.chat(tag, detail)
        case "errorStore":
            let (tag, _) = try fields.sum("storeError")
            self = Self.store(tag)
        case "errorAgent":
            let (tag, detail) = try fields.sum("agentError")
            self = Self.agent(tag, detail)
        default:
            self = .other(kind)
        }
    }

    private static func chat(_ tag: String, _ detail: WireFields) -> ChatFailure {
        switch tag {
        case "noActiveUser": .noActiveUser
        case "userExists": .nameTaken
        case "invalidDisplayName":
            .invalidName(suggestion: (try? detail.value("validName")) ?? "")
        case "invalidConnReq": .invalidLink
        case "unsupportedConnReq": .unsupportedLink
        case "groupUserRole": .roleTooLow
        case "connectionIncognitoChangeProhibited": .identityIsFixed
        case "contactIncognitoCantInvite", "groupIncognitoCantInvite": .incognitoCannotInvite
        case "contactNotActive", "groupMemberNotActive": .notPossibleNow
        case "invalidChatItemUpdate", "invalidChatItemDelete", "fileAlreadyReceiving", "fileCancel":
            .notPossibleNow
        case "fileCancelled": .fileGone
        case "fileSize": .fileTooLarge
        case "fileNotApproved":
            .unknownFileServers(hosts((try? detail.value("unknownServers")) ?? []))
        case "commandError": refusal((try? detail.value("message")) ?? "")
        default: .other(tag)
        }
    }

    /// The core has no cases for these, only text. The text is compared and never shown.
    private static func refusal(_ message: String) -> ChatFailure {
        if message.hasPrefix("incognito not allowed")
            || message.hasSuffix("cannot be accepted incognito")
        {
            .incognitoNotAllowed
        } else if message.hasPrefix("feature not allowed") {
            .featureNotAllowed
        } else if message == "too many reactions" {
            .tooManyReactions
        } else {
            .other("commandError")
        }
    }

    private static func hosts(_ servers: [String]) -> [String] {
        Set(servers.map { ServerAddress($0)?.name ?? "unknown" }).sorted()
    }

    private static func store(_ tag: String) -> ChatFailure {
        switch tag {
        case "userContactLinkNotFound": .noAddress
        case "groupLinkNotFound": .noGroupLink
        case "contactNotFound", "groupNotFound", "pendingConnectionNotFound",
            "contactRequestNotFound":
            .notFound
        default: .other(tag)
        }
    }

    static func agent(_ tag: String, _ detail: WireFields) -> ChatFailure {
        switch tag {
        case "BROKER": return .network
        case "SMP":
            switch try? detail.sum("smpErr").tag {
            case "AUTH": return .linkGone
            case "PROXY": return .network
            case let inner: return .other("SMP \(inner ?? "")")
            }
        case "PROXY": return .network
        case "CMD":
            let inner = try? detail.sum("cmdErr").tag
            return inner == "PROHIBITED" ? .notPossibleNow : .other("CMD \(inner ?? "")")
        case "CONN":
            let inner = try? detail.sum("connErr").tag
            return inner == "DUPLICATE" ? .alreadyConnected : .other("CONN \(inner ?? "")")
        default: return .other(tag)
        }
    }
}
