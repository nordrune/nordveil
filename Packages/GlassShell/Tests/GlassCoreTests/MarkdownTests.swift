// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing

@testable import GlassCore

/// Marks the selection with `[` and `]`, or the caret with `|`.
func marked(_ text: String) -> (text: String, selection: NSRange) {
    let units = Array(text.utf16)
    let plain = text.filter { !"[]|".contains($0) }
    if let caret = units.firstIndex(of: UInt16(ascii: "|")) {
        return (plain, NSRange(location: caret, length: 0))
    }
    let start = units.firstIndex(of: UInt16(ascii: "["))!
    let end = units.firstIndex(of: UInt16(ascii: "]"))!
    return (plain, NSRange(start..<end - 1))
}

/// The text after an edit, with its selection marked the same way.
func result(_ edit: TextEdit?, in text: String) -> String? {
    guard let edit, let next = edit.applied(to: text) else { return nil }
    var units = Array(next.utf16)
    let (start, end) = (edit.selection.location, edit.selection.location + edit.selection.length)
    if start == end {
        units.insert(UInt16(ascii: "|"), at: start)
    } else {
        units.insert(UInt16(ascii: "]"), at: end)
        units.insert(UInt16(ascii: "["), at: start)
    }
    return String(decoding: units, as: UTF16.self)
}

@Suite struct MarkdownStyleTests {
    @Test(arguments: [
        (MarkdownStyle.bold, "a **[big cat]** b"), (.italic, "a _[big cat]_ b"),
        (.strikethrough, "a ~[big cat]~ b"), (.monospace, "a `[big cat]` b"),
        (.spoiler, "a #[big cat]# b"),
    ])
    func addsAndTakesAway(style: MarkdownStyle, formatted: String) {
        let (text, selection) = marked("a [big cat] b")
        #expect(!style.isOn(in: text, selection: selection))
        #expect(result(style.toggle(in: text, selection: selection), in: text) == formatted)

        let (inside, inner) = marked(formatted)
        #expect(style.isOn(in: inside, selection: inner))
        #expect(result(style.toggle(in: inside, selection: inner), in: inside) == "a [big cat] b")

        let outer = NSRange(location: 2, length: inside.utf16.count - 4)
        #expect(style.isOn(in: inside, selection: outer), "The marks are selected as well")
        #expect(result(style.toggle(in: inside, selection: outer), in: inside) == "a [big cat] b")
    }

    @Test(arguments: MarkdownStyle.allCases)
    func spacesStayOutside(style: MarkdownStyle) throws {
        let (text, selection) = marked("a[  word \n]b")
        let edit = try #require(style.toggle(in: text, selection: selection))
        let next = try #require(edit.applied(to: text))
        #expect(next.hasPrefix("a  ") && next.hasSuffix(" \nb"))
        #expect(MarkdownScanner.spans(in: next).map(\.kind) == [.style(style)])
        for nothing in ["a[  ]b", "[ \n ]"] {
            let (text, selection) = marked(nothing)
            #expect(style.toggle(in: text, selection: selection) == nil)
        }
        #expect(style.toggle(in: "word", selection: NSRange(location: 2, length: 0)) == nil)
        #expect(style.toggle(in: "word", selection: NSRange(location: 2, length: 9)) == nil)
        #expect(style.toggle(in: "", selection: NSRange(location: NSNotFound, length: 0)) == nil)
    }

    @Test(arguments: [
        // The core reads no format inside another one.
        (MarkdownStyle.spoiler, "**[code 1234]**", "#[code 1234]#"),
        (.spoiler, "**the [code] is**", "#[the code is]#"),
        (.bold, "*[one star]*", "**[one star]**"),
        (.italic, "**[two]**", "_[two]_"),
        (.bold, "[a ~b~ `c`]", "**[a b c]**"),
        // It reads a format only where a word starts.
        (.spoiler, "pin:[1234]", "#[pin:1234]#"),
        (.bold, "([hello])", "**[(hello)]**"),
        (.bold, "[hello], world", "**[hello]**, world"),
        (.italic, "[foo]bar", "_[foobar]_"),
        (.italic, "[snake_case]", "_[snake_case]_"),
        // The rest of the word can have a format already.
        (.bold, "**a**[b]", "**[ab]**"),
        (.bold, "`View`[s]", "**[Views]**"),
        (.spoiler, "**a c**[b]", "#[a cb]#"),
        (.monospace, "[a`b]", "``[a`b]``"),
        (.monospace, "[`a]", "`` [`a] ``"),
        (.bold, "[👍🏽 ok]", "**[👍🏽 ok]**"),
        // A line at a time, because an empty one ends every format.
        (.bold, "[one\n\ntwo]", "**[one**\n\n**two]**"),
    ])
    func followsTheCore(style: MarkdownStyle, before: String, after: String) {
        let (text, selection) = marked(before)
        #expect(result(style.toggle(in: text, selection: selection), in: text) == after)
    }

    @Test func linesAreTakenApartTogether() {
        let (text, selection) = marked("[**one**\n**two**]")
        #expect(MarkdownStyle.bold.isOn(in: text, selection: selection))
        #expect(
            result(MarkdownStyle.bold.toggle(in: text, selection: selection), in: text)
                == "[one\ntwo]")
        let (half, both) = marked("[**one**\ntwo]")
        #expect(!MarkdownStyle.bold.isOn(in: half, selection: both))
        #expect(
            result(MarkdownStyle.bold.toggle(in: half, selection: both), in: half)
                == "**[one**\n**two]**")
    }

    /// Otherwise a part of the secret would be sent in the open.
    @Test(arguments: ["[a#b]", "/run [this]", "```\n[a]\n```"])
    func refusesWhatWouldNotBeRead(before: String) {
        let (text, selection) = marked(before)
        #expect(MarkdownStyle.spoiler.toggle(in: text, selection: selection) == nil)
    }
}

/// The examples are from `tests/MarkdownTests.hs` at the pin.
@Suite struct MarkdownScannerTests {
    private func styles(_ text: String) -> [String] {
        MarkdownScanner.spans(in: text).map { span in
            let inner = String(decoding: Array(text.utf16)[span.inner], as: UTF16.self)
            return switch span.kind {
            case .style(let style): "\(style) \(inner)"
            case .mention(let name): "@ \(name)"
            }
        }
    }

    @Test(arguments: [
        ("this is **bold formatted** text", ["bold bold formatted"]),
        ("this is *one star* text", ["italic one star"]),
        ("this is *long _bold_ (not italic)* text", ["italic long _bold_ (not italic)"]),
        ("##black secret### text", ["spoiler #black secret##"]),
        ("snippet: `this is #secret_text#`", ["monospace this is #secret_text#"]),
        ("this is * unformatted * text", []), ("this is **unformatted* text", []),
        ("this is*unformatted* text", []), ("this is #unformatted # text", []),
        ("this is !1 long *red* (not bold)! text", []),
        (
            "- *a* _b_ ~c~ `d` #e# @alice",
            ["italic a", "italic b", "strikethrough c", "monospace d", "spoiler e", "@ alice"]
        ),
        (#"\*a* b"#, []), ("_private_var = 1", []), ("__foo__bar", []), ("a__b__", []),
        ("use _snake_case_ here", ["italic snake_case"]), ("__init__.py", ["bold init"]),
        ("*foo**bar**baz*", ["italic foo**bar**baz"]), ("**a****b**", []), ("*a**", []),
        ("**a `**` b**", ["bold a `**` b"]), ("`` x ` y ``", ["monospace x ` y"]),
        ("`` a`", []), ("`a``b`", ["monospace a``b"]), ("*a\nb* c", ["italic a\nb"]),
    ])
    func findsFormats(text: String, found: [String]) { #expect(styles(text) == found) }

    @Test(arguments: [
        ("hello @alice!", ["alice"]), ("hello @alice...", ["alice"]),
        ("hello @alice@example.com", ["alice@example.com"]),
        ("hello @'alice jones'!", ["alice jones"]), ("hello @'a.j.'!", ["a.j."]),
        ("hello @bob @'alice jones!", ["bob"]), ("hello @bob @ alice!", ["bob"]),
        ("@alice\nb", ["alice"]), ("@'a\nb'", []), ("chat @simplex.chat", []),
        ("a@bob.example", []), ("(@bob)", []), ("**hi @bob**", []), ("`@bob`", []),
        ("/start @bob", []), ("/start\n@bob", ["bob"]), ("```\n@bob\n```\n@ann", ["ann"]),
        ("* @bob\n1. @ann\n> @cat\n# @dan", ["bob", "ann", "cat", "dan"]),
        ("| *a* | @b |\n|---|---|", ["b"]), ("*x @bob", []), ("*a*@bob", ["bob"]),
        (#"\@bob"#, []), ("👋🏽 @zoë", ["zoë"]), ("a\r\n@bob\r\nc", ["bob"]),
    ])
    func findsMentions(text: String, names: [String]) {
        #expect(MarkdownScanner.mentions(in: text) == names)
    }
}
