// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// A link the user pasted or scanned, reduced to one safe command argument.
///
/// The core decides whether the link is valid. This only finds it in the text and makes sure that
/// nothing else in the text can reach the command line.
public struct ConnectLink: Equatable, Sendable {
    public let value: String

    public init?(_ text: String) {
        let match = text.split(whereSeparator: \.isWhitespace).first { word in
            let lower = word.lowercased()
            return (lower.hasPrefix("simplex:/") || lower.hasPrefix("https://"))
                && word.contains("#")
                && word.unicodeScalars.allSatisfy { $0.isASCII && $0.value > 0x20 }
        }
        guard let match else { return nil }
        value = String(match)
    }
}

/// What a link leads to, before anything is sent to the other side.
public struct ConnectOffer: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        case prepareContact(InviteLink, JSONValue)
        case prepareGroup(InviteLink, JSONValue, direct: Bool)
        case connect(InviteLink)
        case reconnect(contactID: Int64)
        /// Nothing to send. Opens the chat we already have.
        case open(Conversation)
    }

    public let title: String
    public let detail: String?
    /// Who learns our name when we connect. Nil when nothing is sent.
    public let audience: IdentityAudience?
    public let step: Step

    public init(
        title: String, detail: String? = nil, audience: IdentityAudience? = nil, step: Step
    ) {
        self.title = title
        self.detail = detail
        self.audience = audience
        self.step = step
    }
}
