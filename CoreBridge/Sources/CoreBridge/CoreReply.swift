// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// One JSON reply or event from the upstream core, split into its tag and untouched bytes.
///
/// The core encodes Swift-flavoured sum types as `{"result": {"<tag>": {...}, "_owsf": true}}` or
/// `{"error": {...}}`. Feature code decodes `json` into the types it needs.
public enum CoreReply: Equatable, Sendable {
    case result(tag: String, json: Data)
    case failure(tag: String, json: Data)
    case malformed(json: Data)

    public init(json: Data) {
        guard let root = Self.object(json) else {
            self = .malformed(json: json)
            return
        }
        if let tag = Self.tag(of: root["result"]) {
            self = .result(tag: tag, json: json)
        } else if let tag = Self.tag(of: root["error"]) {
            self = .failure(tag: tag, json: json)
        } else {
            self = .malformed(json: json)
        }
    }

    /// The reply as the core sent it.
    public var json: Data {
        switch self {
        case .result(_, let json), .failure(_, let json), .malformed(let json): json
        }
    }

    static func object(_ json: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: json)) as? [String: Any]
    }

    static func tag(of value: Any?) -> String? {
        guard let fields = value as? [String: Any] else { return nil }
        let tags = fields.keys.filter { $0 != "_owsf" }
        return tags.count == 1 ? tags[0] : nil
    }
}

/// Outcome of opening or migrating the core's own database.
public enum CoreMigration: Equatable, Sendable {
    case ready
    case blocked(tag: String, json: Data)

    public init(json: Data) {
        let tag = CoreReply.tag(of: CoreReply.object(json)) ?? "unknown"
        self = tag == "ok" ? .ready : .blocked(tag: tag, json: json)
    }
}
