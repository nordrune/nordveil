// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

/// `formattedText` the way `sumTypeJSON` writes it, with the `_owsf` marker.
private func segment(_ text: String, _ format: String? = nil) -> String {
    let text = String(decoding: try! JSONEncoder().encode(text), as: UTF8.self)
    return format.map { #"{"format":{"_owsf":true,\#($0)},"text":\#(text)}"# }
        ?? #"{"text":\#(text)}"#
}

private func markup(_ text: String, _ token: String) -> String {
    segment(text, #""markup":{"token":{"_owsf":true,\#(token)}}"#)
}

/// A recorded group message with another text.
private func received(
    _ text: String, _ segments: [String], mentions: String = "{}", quote: String? = nil
) throws -> Message {
    let recorded = Fixture.message("/_reaction #1 26 on")
    var json = try JSONDecoder().decode(JSONValue.self, from: recorded)
    var item = try #require(
        json["result"]?["chatItemReaction"]?["reaction"]?["chatReaction"]?["chatItem"])
    func parsed(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }
    item["content"] = .object([
        "rcvMsgContent": .object([
            "msgContent": .object(["type": .string("text"), "text": .string(text)])
        ])
    ])
    if !segments.isEmpty {
        item["formattedText"] = try parsed("[\(segments.joined(separator: ","))]")
    }
    item["mentions"] = try parsed(mentions)
    if let quote { item["quotedItem"] = try parsed(quote) }
    json = item
    let decoded = try JSONDecoder().decode(WireItem.self, from: JSONEncoder().encode(json))
    return try #require(decoded.message)
}

@Suite struct FormattedTextTests {
    @Test(arguments: [
        (#""bold":{"singleStar":false}"#, MessageSpan.Format.bold),
        // Upstream's apps show one star in italics.
        (#""bold":{"singleStar":true}"#, .italic),
        (#""italic":{}"#, .italic), (#""strikeThrough":{}"#, .strikethrough),
        (#""snippet":{}"#, .monospace), (#""secret":{}"#, .spoiler), (#""small":{}"#, .small),
        (#""colored":{"color":"red"}"#, .coloured(.red)),
        (#""colored":{"color":"magenta"}"#, .coloured(.magenta)),
        (#""command":{"commandStr":"help me"}"#, .command("/help me")),
    ])
    func readsStyles(format: String, style: MessageSpan.Format) throws {
        let message = try received("a x", [segment("a "), segment("x", format)])
        #expect(message.spans == [MessageSpan("a "), MessageSpan("x", style)])
        #expect(message.hasSecret == (style == .spoiler))
    }

    @Test(arguments: [
        ("https://a.example/b", #""uri":{}"#, "https://a.example/b", "https://a.example/b"),
        ("example.com", #""uri":{}"#, "example.com", "https://example.com"),
        (
            "[here](https://a.example)",
            #""hyperLink":{"showText":"here","linkUri":"https://a.example"}"#, "here",
            "https://a.example"
        ),
        ("a@b.example", #""email":{}"#, "a@b.example", "mailto:a@b.example"),
        ("+44 (0) 7777-777", #""phone":{}"#, "+44 (0) 7777-777", "tel:+4407777777"),
    ])
    func readsLinks(text: String, format: String, shown: String, target: String) throws {
        let message = try received(text, [segment(text, format)])
        #expect(message.spans == [MessageSpan(shown, .link(target))])
        #expect(message.copyText == text, "Copied as it was written")
    }

    @Test(arguments: [
        ("contact", "Contact address"), ("invitation", "One-time invitation"),
        ("group", "Group link"), ("channel", "Channel link"), ("relay", "Relay address"),
        ("later", "Contact address"),
    ])
    func connectionLinksSayWhereTheyLead(type: String, title: String) throws {
        let link = "simplex:/a#key?h=smp.example"
        let plain = try received(
            link,
            [
                segment(
                    link,
                    #""simplexLink":{"linkType":"\#(type)","simplexUri":"\#(link)","smpHosts":["smp.example"]}"#
                )
            ])
        #expect(plain.spans == [MessageSpan("\(title) (via smp.example)", .connect(link))])
        let named = try received(
            link,
            [
                segment(
                    link,
                    #""simplexLink":{"showText":"Join","linkType":"\#(type)","simplexUri":"\#(link)","smpHosts":["smp.example"]}"#
                )
            ])
        #expect(named.spans == [MessageSpan("Join (via smp.example)", .connect(link))])
    }

    /// None of these may take the text away.
    @Test(arguments: [
        #""unknown":{"json":{"later":1}}"#, #""later":{"deep":[1]}"#,
        #""colored":{"color":"black"}"#,
        #""colored":{}"#, #""hyperLink":{}"#, #""a":{},"b":{}"#,
        #""simplexName":{"nameInfo":{"nameType":"publicGroup","nameDomain":{"nameTLD":"simplex","domain":"x","subDomain":[]}}}"#,
    ])
    func otherFormatsStayText(format: String) throws {
        let message = try received("a x", [segment("a "), segment("x", format)])
        #expect(message.spans.map(\.text) == ["a ", "x"])
        #expect(message.spans.allSatisfy { $0.format == nil })
    }

    @Test func messageWithoutFormatsIsLeftAlone() throws {
        let message = try received("a *b", [])
        #expect(message.spans.isEmpty && message.plainText == "a *b" && !message.hasSecret)
        let broken = try received("a *b", [#"{"format":{}}"#])
        #expect(broken.spans.isEmpty && broken.plainText == "a *b")
    }

    /// Or a notification would show what was meant to be hidden.
    @Test(arguments: [#"{"format":{"_owsf":true,"italic":{}}}"#, "7"])
    func secretBesideABrokenPieceHidesEverything(broken: String) throws {
        let message = try received(
            "pin #1234#", [broken, segment("1234", #""secret":{}"#)])
        #expect(message.hasSecret && message.spans == [MessageSpan("pin #1234#", .spoiler)])
        #expect(message.plainText == MessageSpan.cover)
    }

    @Test func mentionsNameTheMember() throws {
        let segments = ["bob", "'Mary Ann'", "new", "nobody"].map { name in
            segment(
                "@\(name)",
                #""mention":{"memberName":"\#(name.filter { $0 != "'" })"}"#)
        }
        let message = try received(
            "@bob@'Mary Ann'@new@nobody", segments,
            mentions: #"""
                {"bob":{"memberId":"m2","memberRef":{"groupMemberId":2,"displayName":"bobby",
                "memberRole":"member"}},
                "Mary Ann":{"memberId":"m1","memberRef":{"groupMemberId":1,"displayName":"Mary Ann",
                "localAlias":"Mum","memberRole":"member"}},"new":{"memberId":"m9"}}
                """#)
        #expect(
            message.spans == [
                MessageSpan("@bobby", .mention(memberID: "m2")),
                MessageSpan("@Mum", .mention(memberID: "m1")),
                MessageSpan("@new", .mention(memberID: "m9")), MessageSpan("@nobody"),
            ])
        #expect(message.mentions == ["bob": 2, "Mary Ann": 1])
        #expect(message.editText == "@bob@'Mary Ann'@new@nobody")
    }

    @Test func blocksKeepTheirLines() throws {
        let text = "# Title #\n\n```swift\nlet a\n```\n- one\\*"
        let message = try received(
            text,
            [
                markup("# ", #""headingMark":{"level":1}"#), segment("Title"),
                markup(" #", #""headingClose":{}"#),
                markup("\n\n", #""paragraphBreak":{"lineBreaks":2}"#),
                markup("```swift", #""fenceMark":{"language":"swift"}"#),
                markup("\n", #""hardBreak":{}"#), segment("let a"),
                markup("\n", #""hardBreak":{}"#), markup("```", #""fenceMark":{}"#),
                markup("\n", #""lineBreak":{}"#), markup("- ", #""listMark":{}"#),
                segment("one"), segment("\\", #""escape":{}"#), segment("*"),
            ])
        #expect(message.plainText == "Title\n\nlet a\n- one*")
        #expect(message.spans.first == MessageSpan("Title", .bold))
        #expect(message.spans.contains(MessageSpan("let a", .monospace)))
        #expect(message.spans.last == MessageSpan("*"))
    }

    @Test func hiddenTextStaysHiddenEverywhereElse() throws {
        let message = try received(
            "pin #1234#", [segment("pin "), segment("1234", #""secret":{}"#)],
            quote: #"""
                {"chatDir":{"_owsf":true,"groupSnd":{}},"sentAt":"2026-12-29T23:36:35Z",
                "content":{"type":"text","text":"was #9876#"},"formattedText":
                [{"text":"was "},{"format":{"_owsf":true,"secret":{}},"text":"9876"}]}
                """#)
        #expect(message.summary.hasSuffix("pin \(MessageSpan.cover)"))
        #expect(message.plainText == "pin \(MessageSpan.cover)")
        #expect(message.quote?.text == "was \(MessageSpan.cover)")
        #expect(message.copyText == "pin #1234#" && message.hasSecret)
        var caption = message
        caption.body = .attachment(.photo, caption: "pin #1234#")
        #expect(!caption.summary.contains("1234"))
    }

    @Test func botsAndGroupsWithCommandsAreKnown() throws {
        let recorded = Fixture.message("/_reaction #1 26 on")
        let json = try JSONDecoder().decode(JSONValue.self, from: recorded)
        var group = try #require(
            json["result"]?["chatItemReaction"]?["reaction"]?["chatInfo"]?["group"]?["groupInfo"])
        func read() throws -> Conversation {
            try JSONDecoder().decode(WireGroup.self, from: JSONEncoder().encode(group))
                .conversation
        }
        #expect(try !read().hasCommands)
        #expect(try read().group?.memberID != nil)
        group["groupProfile"]?["groupPreferences"] = .object([
            "commands": .array([.object(["type": .string("command")])])
        ])
        #expect(try read().hasCommands)
    }

    @Test func contactWithCommandsIsKnown() throws {
        let json = try JSONDecoder().decode(JSONValue.self, from: Fixture.setting("/_info @"))
        var contact = try #require(json["result"]?["contactInfo"]?["contact"])
        func read() throws -> Conversation {
            try JSONDecoder().decode(WireContact.self, from: JSONEncoder().encode(contact))
                .conversation
        }
        #expect(try !read().hasCommands)
        contact["mergedPreferences"]?["commands"] = .array([
            .object(["type": .string("command")])
        ])
        #expect(try read().hasCommands)
    }
}
