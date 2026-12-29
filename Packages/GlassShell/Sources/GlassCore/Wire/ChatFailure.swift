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
    case notFound
    case network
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
        case .notFound: "This chat no longer exists."
        case .network: "The server did not answer. Check your connection and try again."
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
        default: .other(tag)
        }
    }

    private static func store(_ tag: String) -> ChatFailure {
        switch tag {
        case "userContactLinkNotFound": .noAddress
        case "contactNotFound", "groupNotFound", "pendingConnectionNotFound",
            "contactRequestNotFound":
            .notFound
        default: .other(tag)
        }
    }

    private static func agent(_ tag: String, _ detail: WireFields) -> ChatFailure {
        switch tag {
        case "BROKER": return .network
        case "SMP":
            switch try? detail.sum("smpErr").tag {
            case "AUTH": return .linkGone
            case "PROXY": return .network
            case let inner: return .other("SMP \(inner ?? "")")
            }
        case "PROXY": return .network
        case "CONN":
            let inner = try? detail.sum("connErr").tag
            return inner == "DUPLICATE" ? .alreadyConnected : .other("CONN \(inner ?? "")")
        default: return .other(tag)
        }
    }
}
