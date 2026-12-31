// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// What the user shared from another app, on its way from the share extension to this one. It never
/// says anything about chats, because the extension knows none.
public struct PendingShare: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case photo
        case video
        case file
    }

    public struct Item: Codable, Equatable, Sendable {
        public let kind: Kind
        /// Of its file in the folder of the share.
        public let name: String

        public init(kind: Kind, name: String) {
            self.kind = kind
            self.name = name
        }

        var attachment: Message.Attachment {
            switch kind {
            case .photo: .photo
            case .video: .video(seconds: 0)
            case .file: .file(name: name)
            }
        }
    }

    public static let limit = MediaSelection.limit
    /// Bytes. The core refuses far less, but the user can still shorten it in the composer.
    public static let textLimit = 200_000
    private static let currentVersion = 1

    private let version: Int
    public let text: String?
    public let items: [Item]
    /// How many were left out, because there were too many or they could not be read.
    public let skipped: Int

    public init(text: String?, items: [Item], skipped: Int = 0) {
        version = Self.currentVersion
        self.text = text
        self.items = items
        self.skipped = skipped
    }

    public var needsFiles: Bool { !items.isEmpty }

    var isValid: Bool {
        version == Self.currentVersion && (text?.isEmpty == false || !items.isEmpty)
            && (text?.utf8.count ?? 0) <= Self.textLimit && items.count <= Self.limit
            && skipped >= 0 && Set(items.map(\.name)).count == items.count
            && items.allSatisfy { FileName.safe($0.name) == $0.name }
    }

    /// One line, such as "2 photos, 1 file, and text", or "Text" alone.
    public var summary: String {
        func count(_ kind: Kind, _ one: String, _ many: String) -> String? {
            let count = items.count { $0.kind == kind }
            return count == 0 ? nil : "\(count) \(count == 1 ? one : many)"
        }
        return [
            count(.photo, "photo", "photos"), count(.video, "video", "videos"),
            count(.file, "file", "files"), text == nil ? nil : items.isEmpty ? "Text" : "text",
        ].compactMap(\.self).formatted()
    }
}

/// The address that brings a share from the extension into the app. Any app can open it, so it only
/// names a folder and carries nothing itself.
public enum ShareHandoff {
    public static let scheme = "nordveil"
    private static let host = "share"

    public static func url(for id: UUID) -> URL {
        URL(string: "\(scheme)://\(host)/\(id.uuidString.lowercased())")!
    }

    /// Nil for anything but exactly such an address.
    public static func id(in url: URL) -> UUID? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            parts.scheme?.lowercased() == scheme, parts.host?.lowercased() == host,
            parts.user == nil, parts.password == nil, parts.port == nil, parts.query == nil,
            parts.fragment == nil, parts.path.hasPrefix("/")
        else { return nil }
        return UUID(uuidString: String(parts.path.dropFirst()))
    }
}

/// Decides from the types alone what the extension reads, in the order it was shared.
public struct SharePlan: Equatable, Sendable {
    public enum Part: Equatable, Sendable {
        /// Text or a web link, with its place among the shared items.
        case text(Int)
        case attachment(PasteSource)
    }

    public let parts: [Part]
    /// Unknown kinds, and attachments above the limit.
    public let skipped: Int

    public init(_ items: [[PasteType]]) {
        var parts: [Part] = []
        var (attachments, skipped) = (0, 0)
        for (index, item) in items.enumerated() {
            if let source = PasteRule.source(of: item, at: index) {
                attachments += 1
                if attachments > PendingShare.limit {
                    skipped += 1
                } else {
                    parts.append(.attachment(source))
                }
            } else if PasteRule.hasText(item) {
                parts.append(.text(index))
            } else {
                skipped += 1
            }
        }
        self.parts = parts
        self.skipped = skipped
    }

    /// One text of all of them. Apps often share a link both alone and inside a text. Nil when there
    /// is nothing in them.
    public static func joined(_ texts: [String]) -> String? {
        var kept: [String] = []
        for text in texts.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
        where !text.isEmpty && !kept.contains(where: { $0.contains(text) }) {
            kept.removeAll { text.contains($0) }
            kept.append(text)
        }
        return kept.isEmpty ? nil : kept.joined(separator: "\n")
    }
}
