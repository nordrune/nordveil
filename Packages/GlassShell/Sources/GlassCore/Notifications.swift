// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// How new messages reach the user while the app is closed.
public enum DeliveryMode: String, CaseIterable, Sendable {
    /// Only while the app is open.
    case off
    /// iOS wakes the app when it chooses, at best every 20 minutes or so.
    case periodic
    /// Needs a push server that signs for this app's own bundle ID.
    case instant

    public var label: String {
        switch self {
        case .off: "Off"
        case .periodic: "Periodic"
        case .instant: "Instant"
        }
    }

    /// Upstream's push servers sign only for upstream's app, so `instant` stays hidden without one.
    public static func available(hasOwnPushServer: Bool) -> [DeliveryMode] {
        hasOwnPushServer ? allCases : [.off, .periodic]
    }
}

/// What a notification may say. It stays in the system's store, outside the app lock.
public enum PreviewMode: String, CaseIterable, Sendable {
    case hidden
    case contact
    case message

    public var label: String {
        switch self {
        case .hidden: "Nothing"
        case .contact: "Name"
        case .message: "Name and message"
        }
    }
}

public struct AlertOptions: Equatable, Sendable {
    public var mode: DeliveryMode
    public var preview: PreviewMode

    public init(mode: DeliveryMode = .off, preview: PreviewMode = .hidden) {
        self.mode = mode
        self.preview = preview
    }

    /// Someone who hides messages in the chat list does not want them on the lock screen either.
    func preview(under privacy: PrivacyOptions) -> PreviewMode {
        preview == .message && !privacy.showsPreviews ? .contact : preview
    }
}

/// Text that may leave the app's own memory for the system notification store.
public struct AlertContent: Equatable, Sendable {
    public let title: String
    public let body: String

    public init(sender: String, text: String, preview: PreviewMode) {
        title = preview == .hidden ? "New message" : sender
        body = preview == .message ? text : ""
    }
}

/// One notification. A newer one with the same ID takes its place.
public struct MessageAlert: Equatable, Sendable {
    public let id: String
    public let content: AlertContent
}

/// What arrived in one background round.
struct AlertDigest {
    private struct Chat {
        let id: String
        var name: String
        /// Newest last. Nil texts are never shown.
        var lines: [(item: Int64, text: String?)]
    }

    private var chats: [Chat] = []

    mutating func add(_ update: CoreEvent) {
        guard !update.isSilenced else { return }
        let user = update.userID ?? 0
        switch update.event {
        case .newMessages(let entries):
            for entry in entries {
                guard let message = entry.message, message.isUnread, !message.isOutgoing,
                    message.isBubble, !message.isDeleted, entry.conversation.reports(message)
                else { continue }
                add(entry.conversation, of: user, item: message.id, message.alertText)
            }
        case .removedMessages(let removals):
            for removal in removals {
                switch removal {
                case .gone(let ref, let id): remove(id, from: ref, of: user)
                case .marked(let entry):
                    remove(entry.itemID, from: entry.conversation.ref, of: user)
                }
            }
        case .conversation(let chat, _) where chat.pendingRequest != nil:
            add(chat, of: user, item: 0, chat.summary)
        case .call(.invitation(let call)):
            chats.removeAll { $0.id == "\(user) call" }
            chats.append(
                Chat(id: "\(user) call", name: call.peer.name, lines: [(0, "Incoming call")]))
        case .updatedMessages, .conversation, .stale, .call, .suspended, .other:
            break
        }
    }

    private mutating func add(
        _ chat: Conversation, of user: Int64, item: Int64, _ text: String?
    ) {
        let id = "\(user) \(chat.id)"
        if let index = chats.firstIndex(where: { $0.id == id }) {
            chats[index].name = chat.name
            chats[index].lines.removeAll { $0.item == item }
            chats[index].lines.append((item, text))
        } else {
            chats.append(Chat(id: id, name: chat.name, lines: [(item, text)]))
        }
    }

    private mutating func remove(_ item: Int64, from ref: ConversationRef, of user: Int64) {
        guard let index = chats.firstIndex(where: { $0.id == "\(user) \(ref.id)" }) else { return }
        chats[index].lines.removeAll { $0.item == item }
        if chats[index].lines.isEmpty { chats.remove(at: index) }
    }

    /// One for each chat, or a single one that does not even say how many there are.
    func alerts(_ preview: PreviewMode) -> [MessageAlert] {
        guard preview != .hidden else {
            return chats.isEmpty
                ? []
                : [
                    MessageAlert(
                        id: "messages",
                        content: AlertContent(sender: "", text: "", preview: .hidden))
                ]
        }
        return chats.map { chat in
            let text = chat.lines.last?.text
            return MessageAlert(
                id: chat.id,
                content: AlertContent(sender: chat.name, text: text ?? "", preview: preview))
        }
    }
}

extension Conversation {
    fileprivate func reports(_ message: Message) -> Bool {
        switch settings?.alerts ?? .all {
        case .all: true
        case .mentions: message.mentionsUser
        case .none: false
        }
    }
}

extension Message {
    /// Nil when the text must not outlive the message, or is meant to be uncovered first.
    fileprivate var alertText: String? { timer != nil || hasSecret ? nil : summary }
}
