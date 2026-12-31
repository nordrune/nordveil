// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// A name that is being typed after `@`.
public struct MentionQuery: Equatable, Sendable {
    public let text: String
    /// From the `@` to the end of the name, in UTF-16 units.
    public let range: NSRange
}

/// Members a message names. The core takes a dictionary from the name in the text, without `@` and
/// quotes, to the ID of the member. It refuses the whole message when a name in it is not in the text.
public enum Mentions {
    public typealias Names = [String: GroupMember.ID]

    /// `maxSndMentions` in the pinned core.
    public static let limit = 3
    /// Longer than any name.
    private static let reach = 100

    // MARK: Finding

    /// The name at the caret. Nil when there is none, or when it was already chosen. `names` lets a
    /// name with spaces be typed without quotes.
    static func query(
        in text: String, selection: NSRange, chosen: Names = [:], names: [String] = []
    ) -> MentionQuery? {
        let units = Array(text.utf16)
        let caret = selection.location
        guard selection.length == 0, caret > 0, caret <= units.count else { return nil }
        let line = units[max(0, caret - reach)..<caret]
        let starts = line.indices.reversed().prefix { units[$0] != UInt16(ascii: "\n") }
        let start = starts.first {
            units[$0] == UInt16(ascii: "@") && ($0 == 0 || isGap(units[$0 - 1]))
        }
        guard let start else { return nil }
        let typed = String(decoding: units[start + 1..<caret], as: UTF16.self)
        let token = token(at: start, in: units)
        guard chosen[caret <= token.end ? token.name : typed] == nil else { return nil }

        var query = typed
        // An `@` before a word that is already there leaves that word alone.
        var end = typed.isEmpty ? caret : max(caret, token.end)
        if typed.hasPrefix("'") {
            query.removeFirst()
            guard !query.contains("'") else { return nil }
        } else if typed.unicodeScalars.contains(where: \.isSpace) {
            guard typed.unicodeScalars.last?.isSpace == false,
                names.contains(where: { matches($0, typed)?.isStart == true })
            else { return nil }
            end += String(decoding: units[caret...], as: UTF16.self).unicodeScalars
                .prefix { !$0.isSpace && !$0.isPunctuation }
                .reduce(0) { $0 + UTF16.width($1) }
        }
        return MentionQuery(text: query, range: NSRange(start..<end))
    }

    private static func isGap(_ unit: UInt16) -> Bool {
        unit == UInt16(ascii: " ") || unit == UInt16(ascii: "\n")
    }

    private static func token(at start: Int, in units: [UInt16]) -> (name: String, end: Int) {
        let rest = units[(start + 1)...]
        if rest.first == UInt16(ascii: "'") {
            let name = rest.dropFirst().prefix {
                $0 != UInt16(ascii: "'") && $0 != UInt16(ascii: "\n")
            }
            let isClosed =
                name.endIndex < units.count && units[name.endIndex] == UInt16(ascii: "'")
            return isClosed
                ? (String(decoding: name, as: UTF16.self), name.endIndex + 1) : ("", start + 1)
        }
        let word = String(
            decoding: rest.prefix { Unicode.Scalar($0)?.isSpace != true }, as: UTF16.self)
        let scalars = MarkdownScanner.withoutPunctuation(Array(word.unicodeScalars))
        let name = String(String.UnicodeScalarView(scalars))
        return (name, start + 1 + name.utf16.count)
    }

    private static func matches(_ name: String, _ query: String) -> (isStart: Bool, Bool)? {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        guard let found = name.range(of: query, options: options) else { return nil }
        return (found.lowerBound == name.startIndex, true)
    }

    /// The members a name can mean, the best first. Our own is not among them.
    static func members(
        _ all: [GroupMember], matching query: String, except own: String?
    ) -> [GroupMember] {
        let ranked = all.compactMap { member -> (rank: Int, member: GroupMember)? in
            guard member.isCurrent, member.role != .relay, own == nil || member.memberID != own,
                !name(for: member.displayName).isEmpty
            else { return nil }
            guard !query.isEmpty else { return (0, member) }
            let found = [member.name, member.displayName].compactMap { matches($0, query) }
            guard !found.isEmpty else { return nil }
            return (found.contains { $0.isStart } ? 0 : 1, member)
        }
        return ranked.sorted {
            if $0.rank != $1.rank { return $0.rank < $1.rank }
            let order = $0.member.name.localizedStandardCompare($1.member.name)
            return order == .orderedSame
                ? $0.member.id < $1.member.id : order == .orderedAscending
        }.map(\.member)
    }

    // MARK: Writing

    /// What the core can read back. It knows no quote inside a name.
    private static func name(for displayName: String) -> String {
        let line = displayName.replacingOccurrences(of: "'", with: "’")
            .split(whereSeparator: \.isNewline).joined(separator: " ")
        return String(line.drop { $0.isWhitespace || $0 == "#" || $0 == "@" })
            .trimmingCharacters(in: .whitespaces)
    }

    /// `@name`, with quotes where the core would otherwise end the name early.
    static func token(for name: String) -> String {
        let needsQuotes =
            name.contains(".") || name.unicodeScalars.contains(where: \.isSpace)
            || name.unicodeScalars.last?.isPunctuation == true
        return needsQuotes ? "@'\(name)'" : "@\(name)"
    }

    /// Puts the member in the place of the query, and drops the ones that are no longer in the text.
    static func insert(
        _ member: GroupMember, for query: MentionQuery, in text: String, chosen: Names
    ) -> (edit: TextEdit, chosen: Names) {
        var chosen = used(chosen, in: text)
        let base = name(for: member.displayName)
        var name = chosen.first { $0.value == member.id }?.key ?? base
        var count = 0
        while let other = chosen[name], other != member.id {
            count += 1
            name = "\(base)_\(count)"
        }
        chosen[name] = member.id

        let units = Array(text.utf16)
        let next = query.range.location + query.range.length
        let follower = next < units.count ? Unicode.Scalar(units[next]) ?? "x" : nil
        let hasGap = follower == " "
        let needsGap = follower.map { !$0.isSpace && !$0.isPunctuation } ?? true
        let token = token(for: name)
        let caret = query.range.location + token.utf16.count + (hasGap || needsGap ? 1 : 0)
        return (
            TextEdit(
                range: query.range, replacement: token + (needsGap ? " " : ""),
                selection: NSRange(location: caret, length: 0)), chosen
        )
    }

    /// The ones the core will find in the text, and not more than it takes.
    static func used(_ chosen: Names, in text: String) -> Names {
        guard !chosen.isEmpty else { return [:] }
        return MarkdownScanner.mentions(in: text).reduce(into: [:]) { used, name in
            guard let id = chosen[name], used.count < limit, !used.values.contains(id) else {
                return
            }
            used[name] = id
        }
    }
}
