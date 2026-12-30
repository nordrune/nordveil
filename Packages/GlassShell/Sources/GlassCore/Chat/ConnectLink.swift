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

extension ConnectLink {
    private static let kinds: Set = ["a", "c", "g", "i", "r"]

    /// The link in a search field, where most web addresses are just words to look for. A short
    /// link names its server, a one-letter kind, and a key after `#`.
    public init?(searching text: String) {
        self.init(text)
        guard let url = URL(string: value), url.scheme?.lowercased() == "https" else { return }
        let path = url.path().split(separator: "/")
        let isShort =
            path.count == 1 && Self.kinds.contains(String(path[0]))
            && url.fragment()?.isEmpty == false
        guard isShort || url.host()?.lowercased() == "simplex.chat" else { return nil }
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
