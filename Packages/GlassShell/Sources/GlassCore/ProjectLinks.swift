// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// Public pages about this project and upstream. They open in the browser, and the app reads none.
public enum ProjectLink: String, CaseIterable, Sendable {
    case feedback = "https://github.com/nordrune/nordveil/issues/new/choose"
    case source = "https://github.com/nordrune/nordveil"
    case releases = "https://github.com/nordrune/nordveil/releases"
    case privacy = "https://github.com/nordrune/nordveil/blob/main/PRIVACY.md"
    case notice = "https://github.com/nordrune/nordveil/blob/main/NOTICE.md"
    case license = "https://github.com/nordrune/nordveil/blob/main/LICENSE"
    case network = "https://simplex.chat"
    case upstreamCore = "https://github.com/simplex-chat/simplex-chat"

    public var url: URL { URL(string: rawValue)! }
}

/// What a new user agrees to. Apple asks for it where people can join public groups.
public enum Terms {
    public static let acknowledgment =
        "By creating a profile, you agree to share only lawful content, respect other people, "
        + "and not send spam."
}
