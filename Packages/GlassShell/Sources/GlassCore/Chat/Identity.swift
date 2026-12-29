// SPDX-License-Identifier: AGPL-3.0-only

/// The name the other side of a chat sees.
public enum ChatIdentity: Equatable, Sendable {
    case profile(String)
    /// A random name that the core made for this one chat.
    case incognito(String)

    public var name: String {
        switch self {
        case .profile(let name), .incognito(let name): name
        }
    }

    public var isIncognito: Bool {
        if case .incognito = self { true } else { false }
    }
}

/// Who learns the user's name when a connection starts, and when.
public enum IdentityAudience: Equatable, Sendable {
    /// Gets a request and decides.
    case request
    /// Sees the name as soon as the connection starts.
    case contact
    case group
    /// Whoever opens the one-time link.
    case invitation

    public func caption(profile: String, incognito: Bool) -> String {
        let name = incognito ? "a random name made for this chat" : "“\(profile)”"
        let sent =
            switch self {
            case .request: "They get a request from \(name)."
            case .contact: "They see \(name) as soon as you connect."
            case .group: "Members see \(name)."
            case .invitation: "Whoever opens the link sees \(name)."
            }
        return incognito ? sent + " “\(profile)” is not shared." : sent
    }
}
