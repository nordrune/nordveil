// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// Takes the parameters out of web links that only tell a site who shared them. Every other
/// character of the text stays as it is, and so does the part after `#`, which carries the keys of
/// connection links.
public enum LinkCleaner {
    private static let names: Set = [
        "_hsenc", "_hsmi", "_openstat", "dclid", "fbclid", "gbraid", "gclid", "gclsrc", "igsh",
        "igshid", "mc_cid", "mc_eid", "mkt_tok", "ml_subscriber", "ml_subscriber_hash", "msclkid",
        "oly_anon_id", "oly_enc_id", "rb_clickid", "ref_src", "ref_url", "s_cid", "si", "spm",
        "srsltid", "ttclid", "twclid", "vero_id", "wbraid", "wickedid", "yclid",
    ]

    static func isTracker(_ name: some StringProtocol) -> Bool {
        let plain = (name.removingPercentEncoding ?? String(name)).lowercased()
        return plain.hasPrefix("utm_") || names.contains(plain)
    }

    public static func clean(_ text: String) -> String {
        var result = ""
        var rest = text[...]
        while let start = nextLink(in: rest) {
            result += rest[..<start]
            let end = self.end(of: rest[start...], after: rest[..<start].last)
            result += cleaned(rest[start..<end])
            rest = rest[end...]
        }
        return result + rest
    }

    private static func nextLink(in text: Substring) -> String.Index? {
        ["https://", "http://"]
            .compactMap { text.range(of: $0, options: .caseInsensitive)?.lowerBound }.min()
    }

    /// Where the link stops. Punctuation and brackets that belong to the sentence around it, and
    /// marks such as `*` on both sides, are not part of it.
    private static func end(of text: Substring, after previous: Character?) -> String.Index {
        var link = text.prefix { !$0.isWhitespace && !"<>\"“”«»".contains($0) }
        while let last = link.last {
            let closes: Character? = [")": "(", "]": "[", "}": "{"][last]
            let isOpen = closes.map { !link.contains($0) } ?? false
            let isMark = last == previous && "*_~`!#'|".contains(last)
            guard isOpen || isMark || ".,;:!?'*`~".contains(last) else { break }
            link = link.dropLast()
        }
        return link.endIndex
    }

    private static func cleaned(_ link: Substring) -> String {
        let fragment = link.firstIndex(of: "#") ?? link.endIndex
        guard let mark = link[..<fragment].firstIndex(of: "?") else { return String(link) }
        let query = link[link.index(after: mark)..<fragment]
        let parts = query.split(separator: "&", omittingEmptySubsequences: false)
        let kept = parts.filter { !isTracker($0.prefix { $0 != "=" }) }
        guard kept.count < parts.count else { return String(link) }
        let isEmpty = kept.allSatisfy(\.isEmpty)
        return link[..<mark] + (isEmpty ? "" : "?" + kept.joined(separator: "&"))
            + link[fragment...]
    }
}
