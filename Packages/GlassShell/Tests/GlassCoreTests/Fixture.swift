// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

@testable import GlassCore

/// JSON recorded from the pinned v7.1.10 core while three throwaway profiles talked to each other.
/// `Fixtures/README.md` says how.
enum Fixture {
    struct Line {
        let who: String
        let command: String?
        let json: Data
        let tag: String
    }

    static let lines = load("core-v7.1.10")
    /// Profiles, settings, servers, and the info screens.
    static let settingsLines = load("settings-v7.1.10")

    /// Edits, reactions, forwarding, message info, and notes.
    static let messageLines = load("messages-v7.1.10")
    /// Photos and files, sent, received, and cancelled.
    static let fileLines = load("files-v7.1.10")
    /// App settings, tags, retention, search, server counters, and a channel.
    static let parityLines = load("parity-v7.1.10")

    /// Voice messages, videos, edited captions, refusals, and a message after a break.
    static let mediaLines = load("media-v7.1.10")
    /// A good backup, one that is cut short, and one with a damaged page.
    static let archiveLines = load("archive-v7.1.10")

    /// The answer for a good backup, or else `cmdOk`.
    static func archive(_ command: String) -> Data {
        let kind = command.prefix { $0 != "{" }
        return archiveLines.first { $0.command?.hasPrefix(kind) == true }?.json
            ?? Data(#"{"result":{"_owsf":true,"cmdOk":{}}}"#.utf8)
    }

    static func media(_ prefix: String, last: Bool = false) -> Data {
        pick(mediaLines, prefix, last)
    }

    private static func load(_ name: String) -> [Line] {
        let url = Bundle.module.url(
            forResource: name, withExtension: "jsonl", subdirectory: "Fixtures")!
        let text = try! String(contentsOf: url, encoding: .utf8)
        return text.split(separator: "\n").map { line in
            let fields =
                try! JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
            let body = (fields["reply"] ?? fields["event"]) as! [String: Any]
            let result = (body["result"] ?? body["error"]) as! [String: Any]
            return Line(
                who: fields["who"] as! String,
                command: fields["cmd"] as? String,
                json: try! JSONSerialization.data(withJSONObject: body),
                tag: result.keys.first { $0 != "_owsf" }!
            )
        }
    }

    static func reply(_ prefix: String, who: String? = nil, last: Bool = false) -> Data {
        let matches = lines.filter {
            $0.command?.hasPrefix(prefix) == true && (who == nil || $0.who == who)
        }
        return (last ? matches.last : matches.first)!.json
    }

    /// Profile L is alone, and A, B, and C know each other. `failed` picks a refused attempt.
    static func setting(
        _ prefix: String, who: String = "A", failed: Bool = false, last: Bool = false
    ) -> Data {
        let matches = settingsLines.filter {
            $0.command?.hasPrefix(prefix) == true && $0.who == who
                && $0.json.starts(with: Data(#"{"error""#.utf8)) == failed
        }
        return (last ? matches.last : matches.first)!.json
    }

    static func message(_ prefix: String, last: Bool = false) -> Data {
        pick(messageLines, prefix, last)
    }

    static func file(_ prefix: String, last: Bool = false) -> Data {
        pick(fileLines, prefix, last)
    }

    static func parity(_ prefix: String, last: Bool = false) -> Data {
        pick(parityLines, prefix, last)
    }

    private static func pick(_ lines: [Line], _ prefix: String, _ last: Bool) -> Data {
        let matches = lines.filter { $0.command?.hasPrefix(prefix) == true }
        return (last ? matches.last : matches.first)!.json
    }

    static func event(_ tag: String, who: String? = nil) -> ChatEvent {
        let line = lines.first {
            $0.command == nil && $0.tag == tag && (who == nil || $0.who == who)
        }
        return ChatEvent(json: line!.json)
    }
}

func conversation(_ id: Int64, _ name: String = "Ann", unread: Int = 0) -> Conversation {
    Conversation(
        ref: .contact(id), name: name, lastActivity: Date(timeIntervalSince1970: Double(id)),
        unread: unread)
}

func message(
    _ id: Int64, _ text: String = "hi", outgoing: Bool = false, delivery: Message.Delivery? = nil,
    unread: Bool = false
) -> Message {
    Message(
        id: id, body: .text(text), isOutgoing: outgoing,
        sentAt: Date(timeIntervalSince1970: 1_000 + Double(id)), delivery: delivery,
        isUnread: unread)
}

func staged(_ name: String, photo: Bool = false) -> StagedFile {
    StagedFile(
        source: FileSource(name: name, key: "k", nonce: "n"),
        kind: photo ? .photo(preview: "data:image/jpg;base64,AAAA") : .file, size: 1)
}

func voiceSource(_ name: String) -> FileSource { FileSource(name: name, key: "k", nonce: "n") }

func attachment(
    _ id: Int64, _ kind: Message.Attachment = .photo, _ transfer: MessageFile.Transfer = .done,
    size: Int64 = 9, outgoing: Bool = false, preview: Data? = nil
) -> Message {
    var message = message(id, outgoing: outgoing)
    message.body = .attachment(kind, caption: "")
    message.preview = preview
    message.file = MessageFile(
        id: id * 10, name: "a.jpg", size: size, isOutgoing: outgoing, transfer: transfer,
        source: transfer == .done || outgoing
            ? FileSource(name: "a.jpg", key: "k", nonce: "n") : nil)
    return message
}

func entry(_ chat: Conversation, _ message: Message) -> ChatEntry {
    ChatEntry(conversation: chat, itemID: message.id, message: message)
}
