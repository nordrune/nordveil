// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// One piece of a message as it is shown, without the marks that made its format.
public struct MessageSpan: Equatable, Sendable {
    public enum Format: Equatable, Sendable {
        case bold
        case italic
        case strikethrough
        case monospace
        /// Hidden until someone taps it.
        case spoiler
        case small
        case coloured(TextInk)
        /// An address for the system: a web page, an email address, or a phone number.
        case link(String)
        /// A contact, group, or channel to connect to in this app.
        case connect(String)
        /// What a tap writes for a bot, with the `/`.
        case command(String)
        /// `memberID` is the same as `GroupMember.memberID`.
        case mention(memberID: String)
    }

    public let text: String
    public let format: Format?

    public init(_ text: String, _ format: Format? = nil) {
        self.text = text
        self.format = format
    }

    /// In the place of hidden text. It does not tell how long that is.
    public static let cover = "••••••"

    /// For places without a tap to uncover anything.
    static func covered(_ spans: [MessageSpan]) -> String {
        spans.map { $0.format == .spoiler ? cover : $0.text }.joined()
    }
}

/// Colours of text on a bubble. Each has its own shade for a light and a dark one, because the
/// colours of the system are too pale for text on our own bubbles.
public enum TextInk: String, CaseIterable, Sendable {
    case red
    case green
    case blue
    case yellow
    case cyan
    case magenta

    /// Links, commands, and mentions of the user.
    public static let link = TextInk.blue

    public struct Shade: Equatable, Sendable {
        public let red: Double
        public let green: Double
        public let blue: Double

        init(_ red: Double, _ green: Double, _ blue: Double) {
            (self.red, self.green, self.blue) = (red, green, blue)
        }
    }

    public func shade(isDark: Bool) -> Shade {
        switch self {
        case .red: isDark ? Shade(1, 0.62, 0.59) : Shade(0.68, 0.08, 0.08)
        case .green: isDark ? Shade(0.45, 0.87, 0.55) : Shade(0.03, 0.36, 0.13)
        case .blue: isDark ? Shade(0.58, 0.8, 1) : Shade(0, 0.27, 0.66)
        case .yellow: isDark ? Shade(0.98, 0.84, 0.35) : Shade(0.42, 0.28, 0)
        case .cyan: isDark ? Shade(0.4, 0.86, 0.94) : Shade(0, 0.33, 0.4)
        case .magenta: isDark ? Shade(0.94, 0.67, 0.98) : Shade(0.52, 0.08, 0.52)
        }
    }
}
