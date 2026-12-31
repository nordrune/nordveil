// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

public struct Reaction: Identifiable, Equatable, Sendable {
    /// The core refuses every other character, and a heart with a variation selector.
    public static let choices = ["👍", "❤", "😂", "😢", "😀", "👎", "🚀", "✅"]
    /// The core refuses more from one person on one message.
    public static let limit = 3

    public let emoji: String
    public let isMine: Bool
    public let count: Int

    public init(emoji: String, isMine: Bool, count: Int) {
        self.emoji = emoji
        self.isMine = isMine
        self.count = count
    }

    public var id: String { emoji }

    /// Asks for the coloured form, because the bare heart is a text symbol.
    public static func label(_ emoji: String) -> String {
        emoji == "❤" ? "❤\u{FE0F}" : emoji
    }
}

/// What the user can do with a message where it is. The core has the final say.
public struct MessageActions: Equatable, Sendable {
    public let canReply: Bool
    public let canReact: Bool
    public let canEdit: Bool
    public let canForward: Bool
    /// The file, or else the text.
    public let canShareFile: Bool
    public let canDeleteForEveryone: Bool
    /// What a tap adds, or removes when it is there. Empty where reactions are off.
    public let reactions: [String]

    public init(for message: Message, in chat: Conversation) {
        let isNote = chat.ref.isNotes
        let isWritten = message.isBubble && !message.isDeleted
        let mine = message.reactions.filter(\.isMine).map(\.emoji)
        canReact = isWritten && !isNote && message.isShared && chat.canReact && chat.canSend
        canReply = isWritten && !isNote && chat.canSend
        canEdit = isWritten && message.isEditable && chat.canSend
        // Without its file, the core forwards only the caption and does not say so.
        canForward = isWritten && (message.attachment == nil || message.file?.source != nil)
        canShareFile = isWritten && message.file?.source != nil
        canDeleteForEveryone =
            isWritten && !isNote && message.isOutgoing && message.canDeleteForEveryone
        reactions =
            !canReact
            ? []
            : mine.count < Reaction.limit
                ? Reaction.choices : Reaction.choices.filter(mine.contains)
    }

    /// What a swipe toggles here. Nil when it is off, and when the message has no room for it.
    public func quickReaction(_ options: ReactionOptions) -> String? {
        options.quick.flatMap { reactions.contains($0) ? $0 : nil }
    }
}

/// `chatItemInfo`, with the names behind its member IDs.
public struct MessageInfo: Equatable, Sendable {
    public struct Version: Identifiable, Equatable, Sendable {
        public let id: Int64
        public let text: String
        public let date: Date

        public init(id: Int64, text: String, date: Date) {
            self.id = id
            self.text = text
            self.date = date
        }
    }

    public struct Recipient: Identifiable, Equatable, Sendable {
        public let id: Int64
        public let name: String
        public let state: String

        public init(id: Int64, name: String, state: String) {
            self.id = id
            self.name = name
            self.state = state
        }
    }

    public struct Reactors: Identifiable, Equatable, Sendable {
        public let emoji: String
        public let names: [String]

        public init(emoji: String, names: [String]) {
            self.emoji = emoji
            self.names = names
        }

        public var id: String { emoji }
    }

    public let message: Message
    /// When this device stored it. Only for messages of others.
    public let receivedAt: Date?
    /// Newest first. One entry when nobody edited it.
    public let versions: [Version]
    /// Only for our own messages in a group. The protocol reports delivery and never reading.
    public let recipients: [Recipient]
    /// Only in groups.
    public let reactors: [Reactors]

    public init(
        message: Message, receivedAt: Date? = nil, versions: [Version] = [],
        recipients: [Recipient] = [], reactors: [Reactors] = []
    ) {
        self.message = message
        self.receivedAt = receivedAt
        self.versions = versions
        self.recipients = recipients
        self.reactors = reactors
    }
}
