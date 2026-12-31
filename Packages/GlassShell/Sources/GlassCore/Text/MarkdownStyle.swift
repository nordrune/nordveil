// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// One change of a text, with what is selected after it. The ranges count UTF-16 units, like the
/// text views of the system.
public struct TextEdit: Equatable, Sendable {
    public let range: NSRange
    public let replacement: String
    public let selection: NSRange

    public init(range: NSRange, replacement: String, selection: NSRange) {
        self.range = range
        self.replacement = replacement
        self.selection = selection
    }

    /// Nil when the range is not in the text.
    public func applied(to text: String) -> String? {
        Range(range, in: text).map { text.replacingCharacters(in: $0, with: replacement) }
    }
}

/// What the menu over a selection can do with the text. The core knows no format inside another, so
/// a new one takes the place of the old one.
public enum MarkdownStyle: CaseIterable, Sendable {
    case bold
    case italic
    case strikethrough
    case monospace
    case spoiler

    public var title: String {
        switch self {
        case .bold: "Bold"
        case .italic: "Italic"
        case .strikethrough: "Strikethrough"
        case .monospace: "Monospace"
        case .spoiler: "Spoiler"
        }
    }

    public var symbol: String {
        switch self {
        case .bold: "bold"
        case .italic: "italic"
        case .strikethrough: "strikethrough"
        case .monospace: "chevron.left.forwardslash.chevron.right"
        case .spoiler: "eye.slash"
        }
    }

    /// Whether all of the selection has this format, so `toggle` takes it away.
    public func isOn(in text: String, selection: NSRange) -> Bool {
        let pieces = Self.pieces(of: Array(text.utf16), Self.formats(in: text), selection)
        return !pieces.isEmpty && pieces.allSatisfy { $0.style == self }
    }

    /// Adds the marks, or takes them away. Nil when the core would not read the result as this
    /// format, so that nobody sends a spoiler that hides nothing.
    public func toggle(in text: String, selection: NSRange) -> TextEdit? {
        let units = Array(text.utf16)
        let formats = Self.formats(in: text)
        var pieces = Self.pieces(of: units, formats, selection)
        guard !pieces.isEmpty else { return nil }
        let removes = pieces.allSatisfy { $0.style == self }
        if !removes {
            pieces = Self.merged(
                pieces.map { $0.style == nil ? widened($0, formats, in: units) : $0 }, in: units)
        }
        let start = pieces[0].range.lowerBound
        let end = pieces[pieces.count - 1].range.upperBound
        var replacement: [UInt16] = []
        var contents: [Range<Int>] = []
        var place = start
        for piece in pieces {
            replacement += units[place..<piece.range.lowerBound]
            place = piece.range.upperBound
            for (index, line) in piece.content.split(
                separator: Self.newline, omittingEmptySubsequences: false
            ).enumerated() {
                if index > 0 { replacement.append(Self.newline) }
                let text = Self.trimmed(line.startIndex..<line.endIndex, in: piece.content)
                let marks = removes || text.isEmpty ? ([], []) : marks(around: line[text])
                replacement += line[..<text.lowerBound] + marks.0
                let content = start + replacement.count
                replacement += line[text]
                if !text.isEmpty { contents.append(content..<start + replacement.count) }
                replacement += marks.1 + line[text.upperBound...]
            }
        }
        guard let first = contents.first, let last = contents.last else { return nil }
        let selected = first.lowerBound..<last.upperBound
        let edit = TextEdit(
            range: NSRange(start..<end), replacement: String(decoding: replacement, as: UTF16.self),
            selection: NSRange(selected))
        guard !removes else { return edit }
        let found = edit.applied(to: text).map(MarkdownScanner.spans) ?? []
        let isRead = contents.allSatisfy { content in
            found.contains { $0.kind == .style(self) && $0.inner == content }
        }
        return isRead ? edit : nil
    }

    // MARK: Pieces

    /// What is selected in one line, with every format it touches.
    private struct Piece {
        var range: Range<Int>
        /// The text without the marks.
        var content: [UInt16]
        /// The one format around all of it.
        var style: MarkdownStyle?
        var spans: [MarkdownScanner.Span]
    }

    private static let newline = UInt16(ascii: "\n")

    private static func isSpace(_ unit: UInt16) -> Bool {
        Unicode.Scalar(unit)?.isSpace == true
    }

    private static func trimmed(_ range: Range<Int>, in units: [UInt16]) -> Range<Int> {
        guard let first = units[range].firstIndex(where: { !isSpace($0) }),
            let last = units[range].lastIndex(where: { !isSpace($0) })
        else { return range.lowerBound..<range.lowerBound }
        return first..<last + 1
    }

    private static func formats(in text: String) -> [MarkdownScanner.Span] {
        MarkdownScanner.spans(in: text).filter {
            if case .style = $0.kind { true } else { false }
        }
    }

    private static func pieces(
        of units: [UInt16], _ formats: [MarkdownScanner.Span], _ selection: NSRange
    ) -> [Piece] {
        guard let selected = Range(selection), !selected.isEmpty, selected.lowerBound >= 0,
            selected.upperBound <= units.count
        else { return [] }
        let lines = units[selected].split(separator: newline).map {
            trimmed($0.startIndex..<$0.endIndex, in: units)
        }
        return merged(
            lines.filter { !$0.isEmpty }.map { piece(covering: $0, formats, in: units) },
            in: units)
    }

    private static func piece(
        covering range: Range<Int>, _ formats: [MarkdownScanner.Span], in units: [UInt16]
    ) -> Piece {
        let touched = formats.filter { $0.outer.overlaps(range) }
        let start = touched.reduce(range.lowerBound) { min($0, $1.outer.lowerBound) }
        let end = touched.reduce(range.upperBound) { max($0, $1.outer.upperBound) }
        return piece(start..<end, touched, in: units)
    }

    private static func piece(
        _ range: Range<Int>, _ spans: [MarkdownScanner.Span], in units: [UInt16]
    ) -> Piece {
        var content: [UInt16] = []
        var place = range.lowerBound
        for span in spans {
            content += units[place..<span.outer.lowerBound] + units[span.inner]
            place = span.outer.upperBound
        }
        content += units[place..<range.upperBound]
        var style: MarkdownStyle?
        if spans.count == 1, spans[0].outer == range, case .style(let only) = spans[0].kind {
            style = only
        }
        return Piece(range: range, content: content, style: style, spans: spans)
    }

    /// Two lines can touch the same format.
    private static func merged(_ pieces: [Piece], in units: [UInt16]) -> [Piece] {
        pieces.reduce(into: []) { result, next in
            guard let last = result.last, last.range.overlaps(next.range) else {
                return result.append(next)
            }
            let range =
                last.range.lowerBound..<max(last.range.upperBound, next.range.upperBound)
            result[result.count - 1] = piece(
                range, last.spans + next.spans.filter { !last.spans.contains($0) }, in: units)
        }
    }

    /// The core sees a format only where a word starts, and `_` only where one ends as well.
    private func widened(
        _ piece: Piece, _ formats: [MarkdownScanner.Span], in units: [UInt16]
    ) -> Piece {
        var (start, end) = (piece.range.lowerBound, piece.range.upperBound)
        let isInWord = start > 0 && !Self.isSpace(units[start - 1])
        while start > 0, !Self.isSpace(units[start - 1]) { start -= 1 }
        let isCut =
            end < units.count && self == .italic
            && Unicode.Scalar(units[end])?.isLetterOrNumber == true
        while isInWord || isCut, end < units.count, !Self.isSpace(units[end]) { end += 1 }
        guard start..<end != piece.range else { return piece }
        return widened(
            Self.piece(covering: start..<end, formats, in: units), formats, in: units)
    }

    private func marks(around content: ArraySlice<UInt16>) -> ([UInt16], [UInt16]) {
        let mark =
            switch self {
            case .bold: "**"
            case .italic: "_"
            case .strikethrough: "~"
            case .spoiler: "#"
            case .monospace: ticks(around: String(decoding: content, as: UTF16.self))
            }
        let units = Array(mark.utf16)
        return (units, units.reversed())
    }

    /// One more than the text has in a row, with a space where the text has its own at an end.
    private func ticks(around content: String) -> String {
        let longest = content.split { $0 != "`" }.map(\.count).max() ?? 0
        let needsSpace = content.hasPrefix("`") || content.hasSuffix("`")
        return String(repeating: "`", count: longest + 1) + (needsSpace ? " " : "")
    }
}
