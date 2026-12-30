// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// A list the user sorts chats into. It stays on this device.
public struct ChatTag: Identifiable, Equatable, Sendable {
    /// `ChatTagData`: what the user types.
    public struct Draft: Encodable, Equatable, Sendable {
        public var emoji: String?
        public var text: String

        public init(emoji: String? = nil, text: String = "") {
            self.emoji = emoji
            self.text = text
        }

        /// The first emoji only, and no spaces around the name.
        public var trimmed: Draft {
            let mark = emoji?.trimmingCharacters(in: .whitespacesAndNewlines).first
            return Draft(
                emoji: mark.map(String.init),
                text: text.split(whereSeparator: \.isNewline).joined(separator: " ")
                    .trimmingCharacters(in: .whitespaces))
        }

        /// The core refuses the same name or the same emoji twice, without a readable reason.
        public func isValid(among tags: [ChatTag], editing id: ChatTag.ID? = nil) -> Bool {
            let draft = trimmed
            return !draft.text.isEmpty
                && !tags.contains {
                    $0.id != id
                        && ($0.text == draft.text
                            || (draft.emoji != nil && $0.emoji == draft.emoji))
                }
        }
    }

    public let id: Int64
    public let emoji: String?
    public let text: String

    public init(id: Int64, emoji: String? = nil, text: String) {
        self.id = id
        self.emoji = emoji
        self.text = text
    }

    public var draft: Draft { Draft(emoji: emoji, text: text) }
    public var title: String { [emoji, text].compactMap(\.self).joined(separator: " ") }
}
