// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

// `formattedText` and `mentions` of an item. The tags are the constructors of `Format` in the pinned
// core, `src/Simplex/Chat/Markdown.hs`, with a small first letter.

/// `CIMention`. The core learns about some members only after they are mentioned.
struct WireMention: Decodable {
    struct Member: Decodable {
        let groupMemberId: Int64
        let displayName: String
        let localAlias: String?
    }

    let memberId: String
    let memberRef: Member?

    func name(or name: String) -> String {
        guard let memberRef else { return name }
        if let alias = memberRef.localAlias, !alias.isEmpty { return alias }
        return memberRef.displayName
    }
}

/// `FormattedText`.
struct WireSegment: Decodable {
    fileprivate enum Block {
        case code
        case heading
    }

    fileprivate enum Token {
        case text(MessageSpan)
        case escape
        /// The end of a line. `endsBlock` is false inside a paragraph, a quote, or a code block.
        case lines(Int, endsBlock: Bool)
        case heading
        case headingEnd
        case fence
    }

    fileprivate let token: Token
    fileprivate let mentioned: String?
    /// Without it the message has to be shown as it was written.
    private let isComplete: Bool

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: WireKey.self)
        let written: String? = try? fields.value("text")
        isComplete = written != nil
        let text = written ?? ""
        guard fields.has("format"), let (tag, format) = try? fields.sum("format") else {
            (token, mentioned) = (.text(MessageSpan(text)), nil)
            return
        }
        // A format this app does not know, or cannot read, still shows its text.
        token = (try? Self.token(tag, format, text)) ?? .text(MessageSpan(text))
        mentioned = tag == "mention" ? try? format.value("memberName") : nil
    }

    private static func token(
        _ tag: String, _ format: WireFields, _ text: String
    ) throws -> Token {
        func span(_ style: MessageSpan.Format?) -> Token { .text(MessageSpan(text, style)) }
        switch tag {
        case "bold":
            // Upstream's apps show `*text*` in italics and `**text**` in bold.
            return span(try format.optional("singleStar") == true ? .italic : .bold)
        case "italic": return span(.italic)
        case "strikeThrough": return span(.strikethrough)
        case "snippet": return span(.monospace)
        case "secret": return span(.spoiler)
        case "small": return span(.small)
        case "colored":
            return span(TextInk(rawValue: try format.value("color")).map { .coloured($0) })
        case "uri":
            let hasScheme = ["http://", "https://"].contains { text.hasPrefix($0) }
            return span(.link(hasScheme ? text : "https://" + text))
        case "hyperLink":
            let shown: String? = try format.optional("showText")
            return .text(MessageSpan(shown ?? text, .link(try format.value("linkUri"))))
        case "simplexLink":
            let shown: String? = try format.optional("showText")
            let hosts: [String] = try format.optional("smpHosts") ?? []
            let title = try shown ?? kind(of: format.value("linkType"))
            return .text(
                MessageSpan(
                    title + (hosts.first.map { " (via \($0))" } ?? ""),
                    .connect(try format.value("simplexUri"))))
        case "command":
            return span(.command("/" + (try format.value("commandStr"))))
        case "email": return span(.link("mailto:" + text))
        case "phone":
            return span(.link("tel:" + text.filter { $0 == "+" || $0.isASCII && $0.isNumber }))
        case "escape": return .escape
        case "markup": return try markup(format, text)
        default: return span(nil)
        }
    }

    private static func kind(of type: String) -> String {
        switch type {
        case "invitation": "One-time invitation"
        case "group": "Group link"
        case "channel": "Channel link"
        case "relay": "Relay address"
        default: "Contact address"
        }
    }

    /// Marks of a whole line. The ones of lists, quotes, and tables stay as they were typed.
    private static func markup(_ format: WireFields, _ text: String) throws -> Token {
        let (tag, detail) = try format.sum("token")
        switch tag {
        case "lineBreak": return .lines(1, endsBlock: true)
        case "softBreak", "hardBreak": return .lines(1, endsBlock: false)
        case "paragraphBreak": return .lines(try detail.value("lineBreaks"), endsBlock: true)
        case "headingMark": return .heading
        case "headingClose": return .headingEnd
        case "fenceMark": return .fence
        default: return .text(MessageSpan(text))
        }
    }

    // MARK: Reading them together

    /// Empty when the core found no format, which leaves `text` as it is. When a piece cannot be read
    /// and another one is hidden, all of the text is.
    static func spans(
        _ list: Lossy<WireSegment>?, of text: String, mentions: [String: WireMention] = [:]
    ) -> [MessageSpan] {
        guard let list else { return [] }
        let segments = list.elements
        guard list.isComplete, segments.allSatisfy(\.isComplete) else {
            return segments.contains(where: \.isSecret) ? [MessageSpan(text, .spoiler)] : []
        }
        var spans: [MessageSpan] = []
        var block: Block?
        /// The line of a fence is not shown, so its end is not either.
        var skipsBreak = false
        for segment in segments {
            let skips = skipsBreak
            skipsBreak = false
            switch segment.token {
            case .text(let span):
                spans.append(segment.shown(span, in: block, mentions))
            case .escape, .headingEnd: break
            case .heading: block = .heading
            case .fence:
                if block == .code {
                    block = nil
                    if spans.last?.text == "\n" { spans.removeLast() }
                } else {
                    block = .code
                    skipsBreak = true
                }
            case .lines(let count, let endsBlock):
                if endsBlock { block = nil }
                if !skips || endsBlock {
                    spans.append(MessageSpan(String(repeating: "\n", count: max(1, count))))
                }
            }
        }
        return spans
    }

    private var isSecret: Bool {
        if case .text(let span) = token { span.format == .spoiler } else { false }
    }

    private func shown(
        _ span: MessageSpan, in block: Block?, _ mentions: [String: WireMention]
    ) -> MessageSpan {
        if let mentioned {
            guard let mention = mentions[mentioned] else { return span }
            return MessageSpan(
                "@" + mention.name(or: mentioned), .mention(memberID: mention.memberId))
        }
        guard span.format == nil else { return span }
        switch block {
        case .code: return MessageSpan(span.text, .monospace)
        case .heading: return MessageSpan(span.text, .bold)
        case nil: return span
        }
    }
}
