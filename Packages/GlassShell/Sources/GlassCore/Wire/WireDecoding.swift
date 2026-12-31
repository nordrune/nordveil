// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

struct WireKey: CodingKey, ExpressibleByStringLiteral {
    let stringValue: String
    var intValue: Int? { nil }

    init(stringValue: String) { self.stringValue = stringValue }
    init(stringLiteral value: String) { stringValue = value }
    init?(intValue: Int) { nil }
}

typealias WireFields = KeyedDecodingContainer<WireKey>

extension KeyedDecodingContainer<WireKey> {
    /// The core's Swift encoding of a sum type: one key per case, plus an `_owsf` marker.
    func sumKey() throws -> WireKey {
        let keys = allKeys.filter { $0.stringValue != "_owsf" }
        guard keys.count == 1 else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: codingPath, debugDescription: "expected one sum type case"))
        }
        return keys[0]
    }

    func sum(_ key: WireKey) throws -> (tag: String, fields: WireFields) {
        try nestedContainer(keyedBy: WireKey.self, forKey: key).sum()
    }

    func sum() throws -> (tag: String, fields: WireFields) {
        let key = try sumKey()
        return (key.stringValue, try nestedContainer(keyedBy: WireKey.self, forKey: key))
    }

    func value<Value: Decodable>(_ key: WireKey) throws -> Value {
        try decode(Value.self, forKey: key)
    }

    func optional<Value: Decodable>(_ key: WireKey) throws -> Value? {
        try decodeIfPresent(Value.self, forKey: key)
    }

    func date(_ key: WireKey) throws -> Date {
        let text: String = try value(key)
        guard let date = WireDate.parse(text) else {
            throw DecodingError.dataCorruptedError(
                forKey: key, in: self, debugDescription: "not a UTC timestamp")
        }
        return date
    }

    func has(_ key: WireKey) -> Bool {
        contains(key) && (try? decodeNil(forKey: key)) == false
    }
}

enum WireDate {
    /// The core writes UTC with zero to twelve fraction digits, which no single system format reads.
    static func parse(_ text: String) -> Date? {
        guard let dot = text.firstIndex(of: ".") else {
            return try? Date(text, strategy: .iso8601)
        }
        let digits = text[dot...].dropFirst().prefix(while: \.isNumber)
        guard !digits.isEmpty, let whole = try? Date(text[..<dot] + "Z", strategy: .iso8601),
            let fraction = Double("0." + digits)
        else { return nil }
        return whole + fraction
    }
}

/// Keeps the elements this app understands, so one new item kind never hides a whole chat.
struct Lossy<Element: Decodable>: Decodable {
    let elements: [Element]
    /// False when something was left out.
    let isComplete: Bool

    private struct Slot: Decodable {
        let element: Element?

        init(from decoder: any Decoder) throws {
            element = try? Element(from: decoder)
        }
    }

    init(from decoder: any Decoder) throws {
        let slots = try [Slot](from: decoder)
        elements = slots.compactMap(\.element)
        isComplete = elements.count == slots.count
    }
}

/// A reply this app expects, with the case names that may carry it.
protocol WireBody: Decodable {
    static var tags: Set<String> { get }
}

enum WireReply {
    static func decode<Body: WireBody>(
        _ type: Body.Type = Body.self, from json: Data
    ) throws -> Body {
        let envelope: Envelope<Body>
        do {
            envelope = try JSONDecoder().decode(Envelope<Body>.self, from: json)
        } catch {
            throw ChatFailure.unreadableReply
        }
        return try envelope.outcome.get()
    }

    private struct Envelope<Body: WireBody>: Decodable {
        let outcome: Result<Body, ChatFailure>

        init(from decoder: any Decoder) throws {
            let root = try decoder.container(keyedBy: WireKey.self)
            guard root.contains("result") else {
                outcome = .failure(try root.value("error"))
                return
            }
            let result = try root.nestedContainer(keyedBy: WireKey.self, forKey: "result")
            let key = try result.sumKey()
            outcome =
                Body.tags.contains(key.stringValue)
                ? .success(try result.value(key))
                : .failure(.unexpectedReply(key.stringValue))
        }
    }
}
