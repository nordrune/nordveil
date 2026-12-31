// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

public struct Message: Identifiable, Equatable, Sendable {
    public enum Body: Equatable, Sendable {
        case text(String)
        /// A photo or another file, with its caption.
        case attachment(Attachment, caption: String)
        /// A line from the core, such as a member joining.
        case notice(String)
        /// One call, which changes as the call goes on.
        case call(CallRecord)
        /// A chat preference line. New chats start with about ten of them.
        case setting(String)
    }

    public enum Attachment: Equatable, Sendable {
        case photo
        /// Zero when its sender did not say.
        case video(seconds: Int)
        case voice(seconds: Int)
        case file(name: String)

        public var label: String {
            switch self {
            case .photo: "Photo"
            case .video(let seconds): seconds > 0 ? "Video, \(Self.time(seconds))" : "Video"
            case .voice(let seconds): "Voice message, \(Self.time(seconds))"
            case .file(let name): name.isEmpty ? "File" : name
            }
        }

        public static func time(_ seconds: Int) -> String {
            Duration.seconds(max(0, seconds)).formatted(.time(pattern: .minuteSecond))
        }

        public var symbol: String {
            switch self {
            case .photo: "photo"
            case .video: "video"
            case .voice: "waveform"
            case .file: "doc"
            }
        }
    }

    /// Raw values order the normal path, so a late reply never undoes a newer status.
    public enum Delivery: Int, Equatable, Sendable {
        case sending
        case sent
        case delivered
        case failed
    }

    public struct Quote: Equatable, Sendable {
        public let messageID: Int64?
        public let sender: String?
        public let text: String

        public init(messageID: Int64?, sender: String?, text: String) {
            self.messageID = messageID
            self.sender = sender
            self.text = text
        }
    }

    public let id: Int64
    public var body: Body
    public var isOutgoing: Bool
    public var sender: String?
    /// The sender's `GroupMember.id`. Nil outside groups and for our own messages.
    public var senderMemberID: Int64?
    /// What the whole group knows the sender by. It is random and differs from group to group.
    public var senderID: String?
    public var senderImage: ProfileImage?
    public var sentAt: Date
    public var delivery: Delivery?
    public var quote: Quote?
    public var isUnread: Bool
    public var isEdited: Bool
    public var isDeleted: Bool
    public var canDeleteForEveryone: Bool
    /// Our own text or caption, while the core still accepts a new version.
    public var isEditable: Bool
    /// What an edit of the caption sends back, so the picture and the length stay as they are. Nil
    /// for plain text.
    var content: JSONValue?
    /// The user is named in it.
    public var mentionsUser: Bool
    /// The text or caption as it is shown. Empty when it has no format.
    public var spans: [MessageSpan]
    /// Whom it names, for an edit that keeps them. Members we do not know are left out.
    var mentions: Mentions.Names
    public var isForwarded: Bool
    /// The other side has it under the same ID, which reactions need.
    public var isShared: Bool
    public var reactions: [Reaction]
    public var file: MessageFile?
    /// The small picture inside the message, encoded.
    public var preview: Data?
    /// Seconds after which it disappears for everyone. Nil when it stays.
    public var timer: Int?
    /// Whether our server passed it on, so theirs never saw this device. Nil until it is sent.
    public var isPrivatelyRouted: Bool?

    public init(
        id: Int64,
        body: Body,
        isOutgoing: Bool,
        sender: String? = nil,
        senderMemberID: Int64? = nil,
        senderID: String? = nil,
        senderImage: ProfileImage? = nil,
        sentAt: Date = .distantPast,
        delivery: Delivery? = nil,
        quote: Quote? = nil,
        isUnread: Bool = false,
        isEdited: Bool = false,
        isDeleted: Bool = false,
        canDeleteForEveryone: Bool = false,
        isEditable: Bool = false,
        content: JSONValue? = nil,
        mentionsUser: Bool = false,
        spans: [MessageSpan] = [],
        mentions: [String: Int64] = [:],
        isForwarded: Bool = false,
        isShared: Bool = false,
        reactions: [Reaction] = [],
        file: MessageFile? = nil,
        preview: Data? = nil,
        timer: Int? = nil,
        isPrivatelyRouted: Bool? = nil
    ) {
        self.id = id
        self.body = body
        self.isOutgoing = isOutgoing
        self.sender = sender
        self.senderMemberID = senderMemberID
        self.senderID = senderID
        self.senderImage = senderImage
        self.sentAt = sentAt
        self.delivery = delivery
        self.quote = quote
        self.isUnread = isUnread
        self.isEdited = isEdited
        self.isDeleted = isDeleted
        self.canDeleteForEveryone = canDeleteForEveryone
        self.isEditable = isEditable
        self.content = content
        self.mentionsUser = mentionsUser
        self.spans = spans
        self.mentions = mentions
        self.isForwarded = isForwarded
        self.isShared = isShared
        self.reactions = reactions
        self.file = file
        self.preview = preview
        self.timer = timer
        self.isPrivatelyRouted = isPrivatelyRouted
    }

    public var attachment: Attachment? {
        if case .attachment(let attachment, _) = body { attachment } else { nil }
    }

    /// A photo small enough to be kept in memory.
    var opensAsPhoto: Bool {
        attachment == .photo && file.map { $0.size <= MessageFile.photoLimit } == true
    }

    /// A video the system can play. Any other kind opens as a file.
    var opensAsVideo: Bool {
        if case .video = attachment {
            file.map { FileName.isVideo($0.name) } == true
        } else {
            false
        }
    }

    /// A voice message small enough to be kept in memory while it plays.
    public var isPlayable: Bool {
        guard case .voice = attachment, !isDeleted, let file, file.source != nil else {
            return false
        }
        return file.size <= MessageFile.voiceLimit
    }

    /// Part of the text is hidden until someone taps it.
    public var hasSecret: Bool { spans.contains { $0.format == .spoiler } }

    /// What the composer starts an edit with. A photo without a caption starts empty.
    public var editText: String { copyText ?? "" }

    /// Text to copy or quote. Nil when there is nothing a person wrote.
    public var copyText: String? {
        guard !isDeleted else { return nil }
        switch body {
        case .text(let text), .attachment(_, caption: let text): return text.isEmpty ? nil : text
        case .notice, .setting, .call: return nil
        }
    }

    /// What someone wrote, for places that show it without its formats. Hidden text stays hidden.
    public var plainText: String? {
        guard let copyText else { return nil }
        return spans.isEmpty ? copyText : MessageSpan.covered(spans)
    }

    public var isBubble: Bool {
        switch body {
        case .text, .attachment: true
        case .notice, .setting, .call: false
        }
    }

    public var summary: String {
        if isDeleted { return "Deleted message" }
        let line =
            switch body {
            case .text(let text): plainText ?? text
            case .notice(let text), .setting(let text): text
            case .attachment(let attachment, _): plainText ?? attachment.label
            case .call(let record): record.label(isOutgoing: isOutgoing)
            }
        if let sender, isBubble, !isOutgoing { return "\(sender): \(line)" }
        return line
    }

    /// The order of a chat. Messages can arrive in another one.
    func isBefore(_ other: Message) -> Bool { (sentAt, id) < (other.sentAt, other.id) }

    /// Newer copy of the same message, without letting an older send or file status win.
    public func replacing(_ old: Message) -> Message {
        var next = self
        if let file, let previous = old.file { next.file = file.replacing(previous) }
        if let new = delivery, let previous = old.delivery, new != .failed,
            previous.rawValue > new.rawValue, previous != .failed
        {
            next.delivery = previous
        }
        return next
    }
}

public struct MessagePage: Equatable, Sendable {
    public let conversation: Conversation
    public let messages: [Message]
    /// Oldest item in the page, visible or not. Pass it back to load the page before.
    public let cursor: Int64?
    public let hasOlder: Bool

    public init(conversation: Conversation, messages: [Message], cursor: Int64?, hasOlder: Bool) {
        self.conversation = conversation
        self.messages = messages
        self.cursor = cursor
        self.hasOlder = hasOlder
    }
}

/// One line of a thread as shown: a message, or a folded run of preference lines.
public enum ThreadRow: Identifiable, Equatable, Sendable {
    case day(Date)
    case message(Message, showsSender: Bool)
    case settings(id: Int64, lines: [String])

    public var id: String {
        switch self {
        case .day(let date): "day-\(Int(date.timeIntervalSince1970))"
        case .message(let message, _): "message-\(message.id)"
        case .settings(let id, _): "settings-\(id)"
        }
    }

    public static func rows(for messages: [Message], calendar: Calendar = .current) -> [ThreadRow] {
        var rows: [ThreadRow] = []
        var day: Date?
        var previousSender: String?
        for message in messages {
            let start = calendar.startOfDay(for: message.sentAt)
            if start != day {
                day = start
                previousSender = nil
                rows.append(.day(start))
            }
            if case .setting(let line) = message.body {
                previousSender = nil
                if case .settings(let id, let lines)? = rows.last {
                    rows[rows.count - 1] = .settings(id: id, lines: lines + [line])
                } else {
                    rows.append(.settings(id: message.id, lines: [line]))
                }
                continue
            }
            // Two members can have the same name.
            let sender =
                message.isBubble && !message.isOutgoing ? message.senderID ?? message.sender : nil
            rows.append(.message(message, showsSender: sender != nil && sender != previousSender))
            previousSender = sender
        }
        return rows
    }
}
