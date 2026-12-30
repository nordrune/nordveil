// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// Public pages of this project. They open in the browser, and the app reads none of them.
public enum ProjectLink: String, CaseIterable, Sendable {
    case privacy = "blob/main/PRIVACY.md"
    case notice = "blob/main/NOTICE.md"

    public var url: URL {
        URL(string: "https://github.com/nordrune/nordveil")!.appending(path: rawValue)
    }
}

/// What a new user agrees to. Apple asks for it where people can join public groups.
public enum Terms {
    public static let acknowledgment =
        "By creating a profile, you agree to share only lawful content, respect other people, "
        + "and not send spam."
}
