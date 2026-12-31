// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// Finds the formats and mentions the core will find in a text, before it is sent. Follows
/// `parsedMarkdown` in the pinned core, `src/Simplex/Chat/Markdown.hs`. Where that also reads links,
/// phone numbers, and table cells, this one sees words, so it can miss a mention but not invent one.
struct MarkdownScanner {
    enum Kind: Equatable {
        case style(MarkdownStyle)
        case mention(String)
    }

    /// Both ranges count UTF-16 units, like the text views of the system.
    struct Span: Equatable {
        let kind: Kind
        /// With the marks around it.
        let outer: Range<Int>
        let inner: Range<Int>
    }

    private struct Unit {
        let scalar: Unicode.Scalar
        let offset: Int

        var end: Int { offset + UTF16.width(scalar) }
    }

    private typealias Line = ArraySlice<Unit>

    private enum Block {
        case none
        case paragraph
        case list
        case quote
    }

    private struct Fence {
        let mark: Unicode.Scalar
        let count: Int
    }

    private(set) var spans: [Span] = []
    /// The lines that are read together, because a format can go on in the next one.
    private var run: [Unit] = []

    static func spans(in text: String) -> [Span] {
        var scanner = MarkdownScanner()
        scanner.read(text)
        return scanner.spans
    }

    static func mentions(in text: String) -> [String] {
        spans(in: text).compactMap { if case .mention(let name) = $0.kind { name } else { nil } }
    }

    // MARK: Blocks

    private mutating func read(_ text: String) {
        var offset = 0
        let units = text.unicodeScalars.map { scalar in
            defer { offset += UTF16.width(scalar) }
            return Unit(scalar: scalar, offset: offset)
        }
        var lines = units.split(omittingEmptySubsequences: false) { $0.scalar == "\n" }
        if lines.last?.isEmpty == true { lines.removeLast() }
        lines = lines.map { $0.last?.scalar == "\r" ? $0.dropLast() : $0 }
        if lines.count == 1, Self.isCommand(lines[0]) { return }

        var block = Block.none
        var fence: Fence?
        for (index, line) in lines.enumerated() {
            if let open = fence {
                if Self.closes(line, open) { fence = nil }
                continue
            }
            if Self.isBlank(line) {
                flush()
                block = .none
            } else if index < lines.count - 1, let open = Self.fence(line) {
                flush()
                block = .none
                fence = open
            } else if let title = Self.heading(line) {
                flush()
                run = Array(title)
                flush()
                block = .none
            } else if Self.isRule(line) {
                flush()
                block = .none
            } else if let (item, number) = Self.listItem(line),
                block != .paragraph || number == nil || number == "1"
            {
                flush()
                run = Array(item)
                block = .list
            } else if let quote = Self.quote(line) {
                if block != .quote || Self.isBlank(quote) { flush() }
                append(quote)
                block = .quote
            } else if block == .list, let first = line.first, Self.isIndent(first.scalar) {
                append(line.drop { Self.isIndent($0.scalar) })
            } else {
                if block != .paragraph { flush() }
                append(line)
                block = .paragraph
            }
        }
        flush()
    }

    private mutating func append(_ line: Line) {
        if let last = run.last { run.append(Unit(scalar: "\n", offset: last.end)) }
        run += line
    }

    private static func isCommand(_ line: Line) -> Bool {
        let text = line.drop { $0.scalar == " " }
        return text.first?.scalar == "/" && text.count > 1
    }

    private static func isIndent(_ scalar: Unicode.Scalar) -> Bool {
        scalar == " " || scalar == "\t"
    }

    private static func isBlank(_ line: Line) -> Bool { line.allSatisfy { $0.scalar.isSpace } }

    private static func fence(_ line: Line) -> Fence? {
        let text = line.drop { isIndent($0.scalar) }
        guard let mark = text.first?.scalar, mark == "`" || mark == "~" else { return nil }
        let count = text.prefix { $0.scalar == mark }.count
        let hasTicks = text.dropFirst(count).contains { $0.scalar == "`" }
        guard count >= 3, mark == "~" || !hasTicks else { return nil }
        return Fence(mark: mark, count: count)
    }

    private static func closes(_ line: Line, _ fence: Fence) -> Bool {
        let text = line.drop { $0.scalar.isSpace }
        let count = text.prefix { $0.scalar == fence.mark }.count
        return count >= fence.count && isBlank(text.dropFirst(count))
    }

    private static func heading(_ line: Line) -> Line? {
        let text = line.drop { isIndent($0.scalar) }
        let count = text.prefix { $0.scalar == "#" }.count
        let title = text.dropFirst(count)
        guard 1...6 ~= count, title.first?.scalar == " ", !isBlank(title) else { return nil }
        return title.drop { isIndent($0.scalar) }
    }

    private static func isRule(_ line: Line) -> Bool {
        let marks = line.filter { !isIndent($0.scalar) }
        guard let mark = marks.first?.scalar, "-*_".unicodeScalars.contains(mark) else {
            return false
        }
        return marks.count >= 3 && marks.allSatisfy { $0.scalar == mark }
    }

    /// `number` is nil for a bullet.
    private static func listItem(_ line: Line) -> (item: Line, number: String?)? {
        var text = line.drop { isIndent($0.scalar) }
        let digits = text.prefix { ("0"..."9").contains($0.scalar) }
        text = text.dropFirst(digits.count)
        guard let mark = text.first?.scalar, digits.count <= 9,
            (digits.isEmpty ? "-*+" : ".)").unicodeScalars.contains(mark)
        else { return nil }
        text = text.dropFirst()
        guard text.first?.scalar == " ", !isBlank(text) else { return nil }
        let number = String(String.UnicodeScalarView(digits.map(\.scalar)))
        return (text.dropFirst(), digits.isEmpty ? nil : number)
    }

    private static func quote(_ line: Line) -> Line? {
        let text = line.drop { isIndent($0.scalar) }
        guard text.first?.scalar == ">" else { return nil }
        let rest = text.dropFirst()
        guard let next = rest.first else { return rest }
        return isIndent(next.scalar) ? rest.dropFirst() : nil
    }

    // MARK: Formats

    private mutating func flush() {
        var place = 0
        while place < run.count { place = fragment(at: place) }
        run = []
    }

    private func scalar(_ place: Int) -> Unicode.Scalar? {
        run.indices.contains(place) ? run[place].scalar : nil
    }

    /// The first place from `start` on where the condition holds, or the end.
    private func find(from start: Int, _ condition: (Unicode.Scalar) -> Bool) -> Int {
        var place = start
        while let next = scalar(place), !condition(next) { place += 1 }
        return place
    }

    private func string(_ range: Range<Int>) -> String {
        String(String.UnicodeScalarView(run[range].map(\.scalar)))
    }

    private mutating func add(_ kind: Kind, _ outer: Range<Int>, _ inner: Range<Int>) {
        spans.append(
            Span(
                kind: kind, outer: run[outer.lowerBound].offset..<run[outer.upperBound - 1].end,
                inner: run[inner.lowerBound].offset..<run[inner.upperBound - 1].end))
    }

    /// Reads one piece and returns where the next one starts.
    private mutating func fragment(at start: Int) -> Int {
        let mark = run[start].scalar
        let end: Int? =
            switch mark {
            case " ", "\n": start + 1
            case "*", "_", "~": double(mark, at: start) ?? single(mark, at: start)
            case "`": code(at: start)
            case "#": secret(at: start) ?? find(from: start) { $0 == " " || $0 == "\n" }
            case "!": coloured(at: start)
            case "@": mention(at: start)
            case "/": prefixed(at: start)?.end
            case "\\": isEscape(start) ? start + 2 : nil
            default: nil
            }
        return end ?? word(at: start)
    }

    private func word(at start: Int) -> Int {
        var place = start
        while let next = scalar(place), next != " ", next != "\n", !isEscape(place) { place += 1 }
        return max(place, start + 1)
    }

    private func isEscape(_ place: Int) -> Bool {
        guard scalar(place) == "\\", let next = scalar(place + 1) else { return false }
        return next.isASCII && (next.isPunctuation || next.isSymbol)
    }

    private static func style(of mark: Unicode.Scalar, isDouble: Bool) -> MarkdownStyle {
        switch mark {
        case "~": .strikethrough
        // One star is `bold` with `singleStar`, which upstream's apps show in italics.
        default: isDouble ? .bold : .italic
        }
    }

    /// Whether a mark is part of the text because of what follows it.
    private func isInside(_ mark: Unicode.Scalar, before place: Int) -> Bool {
        guard let next = scalar(place) else { return false }
        return next == mark || mark == "_" && next.isLetterOrNumber
    }

    private mutating func double(_ mark: Unicode.Scalar, at start: Int) -> Int? {
        guard scalar(start + 1) == mark else { return nil }
        var end = start + 2
        while let next = scalar(end), next != mark {
            end = next == "`" ? codeText(at: end) : end + 1
        }
        guard scalar(end) == mark, scalar(end + 1) == mark, !isInside(mark, before: end + 2),
            isText(start + 2..<end)
        else { return nil }
        add(.style(Self.style(of: mark, isDouble: true)), start..<end + 2, start + 2..<end)
        return end + 2
    }

    private func isText(_ range: Range<Int>) -> Bool {
        guard let first = scalar(range.lowerBound), !range.isEmpty else { return false }
        return !first.isSpace && !run[range.upperBound - 1].scalar.isSpace
    }

    private mutating func single(_ mark: Unicode.Scalar, at start: Int) -> Int {
        let style = Kind.style(Self.style(of: mark, isDouble: false))
        var end = start + 1
        reading: while let next = scalar(end), next != "\n" {
            switch next {
            case "`": end = codeText(at: end)
            case mark:
                let marks = find(from: end) { $0 != mark }
                guard marks - end > 1 || isInside(mark, before: marks) else { break reading }
                end = marks
            default: end += 1
            }
        }
        if scalar(end) == mark {
            let inner = start + 1..<end
            if !inner.isEmpty, scalar(start + 1) != " ", scalar(end - 1) != " " {
                add(style, start..<end + 1, inner)
            }
            return end + 1
        }
        let line = find(from: start + 1) { $0 == mark || $0 == "\n" }
        guard scalar(line) == "\n" else { return line }
        let close = find(from: line + 1) { $0 == mark }
        guard scalar(close) == mark, line > start + 1, isText(start + 1..<close) else {
            return line
        }
        add(style, start..<close + 1, start + 1..<close)
        return close + 1
    }

    /// Code inside another format, which hides the marks in it.
    private func codeText(at start: Int) -> Int {
        let open = find(from: start) { $0 != "`" }
        return codeEnd(open, count: open - start, crossesLines: false) ?? open
    }

    private func codeEnd(_ start: Int, count: Int, crossesLines: Bool) -> Int? {
        var place = start
        while true {
            let ticks = find(from: place) { $0 == "`" || $0 == "\n" && !crossesLines }
            guard scalar(ticks) == "`" else { return nil }
            place = find(from: ticks) { $0 != "`" }
            if place - ticks == count { return place }
        }
    }

    private mutating func code(at start: Int) -> Int {
        let open = find(from: start) { $0 != "`" }
        let count = open - start
        guard let end = codeEnd(open, count: count, crossesLines: true) else { return open }
        var inner = open..<end - count
        if inner.count > 2, scalar(inner.lowerBound) == " ", scalar(inner.upperBound - 1) == " ",
            run[inner].contains(where: { $0.scalar != " " })
        {
            inner = inner.lowerBound + 1..<inner.upperBound - 1
        }
        add(.style(.monospace), start..<end, inner)
        return end
    }

    private mutating func secret(at start: Int) -> Int? {
        let text = find(from: start) { $0 != "#" }
        let close = find(from: text) { $0 == "#" }
        guard scalar(close) == "#", isText(text..<close) else { return nil }
        let end = find(from: close) { $0 != "#" }
        add(.style(.spoiler), start..<end, start + 1..<end - 1)
        return end
    }

    private static let colours: Set = [
        "-", "r", "red", "g", "green", "b", "blue", "y", "yellow", "c", "cyan", "m", "magenta",
        "1", "2", "3", "4", "5", "6",
    ]

    private func coloured(at start: Int) -> Int? {
        let space = find(from: start) { $0.isSpace }
        guard let next = scalar(space), next != "\n",
            Self.colours.contains(string(start + 1..<space))
        else { return nil }
        let end = find(from: space + 1) { $0 == "!" }
        return scalar(end) == "!" && isText(space + 1..<end) ? end + 1 : nil
    }

    private mutating func mention(at start: Int) -> Int? {
        let word = find(from: start) { $0 == " " || $0 == "\n" }
        let name = Self.withoutPunctuation(run[start + 1..<word].map(\.scalar))
        // `@name.example` is a name in SimpleX's registry.
        if name.contains("."),
            name.allSatisfy({ $0.isASCII && $0.isLetterOrNumber || $0 == "." || $0 == "-" })
        {
            return word
        }
        guard let found = prefixed(at: start) else { return nil }
        if !found.name.isEmpty {
            let inner = found.name.lowerBound..<found.name.upperBound
            let isQuoted = inner.lowerBound > start + 1
            add(
                .mention(string(inner)), start..<(isQuoted ? found.end : inner.upperBound), inner)
        }
        return found.end
    }

    /// A name after `@` or `/`. It ends at a space, or at the second quote.
    private func prefixed(at start: Int) -> (name: Range<Int>, end: Int)? {
        let isQuoted = scalar(start + 1) == "'"
        let first = start + (isQuoted ? 2 : 1)
        guard let next = scalar(first), next > " ", !"#@'".unicodeScalars.contains(next) else {
            return nil
        }
        if isQuoted {
            let end = find(from: first) { $0 == "'" || $0 == "\n" }
            return scalar(end) == "'" ? (first..<end, end + 1) : nil
        }
        let end = find(from: first) { $0.isSpace }
        let name = Self.withoutPunctuation(run[first..<end].map(\.scalar))
        return (first..<first + name.count, end)
    }

    static func withoutPunctuation(_ name: [Unicode.Scalar]) -> ArraySlice<Unicode.Scalar> {
        name.prefix((name.lastIndex { !$0.isPunctuation } ?? -1) + 1)
    }
}

extension Unicode.Scalar {
    /// These four say the same as `Data.Char` in the core.
    var isSpace: Bool {
        "\u{9}"..."\u{D}" ~= self || properties.generalCategory == .spaceSeparator
    }

    var isPunctuation: Bool {
        switch properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
            .initialPunctuation, .finalPunctuation, .otherPunctuation:
            true
        default: false
        }
    }

    var isSymbol: Bool {
        switch properties.generalCategory {
        case .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol: true
        default: false
        }
    }

    var isLetterOrNumber: Bool {
        switch properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
            .decimalNumber, .letterNumber, .otherNumber:
            true
        default: false
        }
    }
}

extension UInt16 {
    init(ascii scalar: Unicode.Scalar) { self = UInt16(UInt8(ascii: scalar)) }
}
