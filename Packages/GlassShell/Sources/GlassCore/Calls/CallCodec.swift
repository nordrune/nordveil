// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// `RTCSessionDescription` as browsers and upstream's apps write it.
public struct SessionDescription: Codable, Equatable, Sendable, CustomStringConvertible,
    CustomReflectable
{
    public enum Kind: String, Codable, Sendable {
        case offer
        case answer
        case pranswer
        case rollback
    }

    public let type: Kind
    public let sdp: String

    public init(type: Kind, sdp: String) {
        self.type = type
        self.sdp = sdp
    }

    public var description: String { "SessionDescription(redacted)" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// `RTCIceCandidate`. It names IP addresses.
public struct IceCandidate: Codable, Equatable, Sendable, CustomStringConvertible,
    CustomReflectable
{
    public let candidate: String
    public let sdpMid: String?
    public let sdpMLineIndex: Int?

    public init(candidate: String, sdpMid: String?, sdpMLineIndex: Int?) {
        self.candidate = candidate
        self.sdpMid = sdpMid
        self.sdpMLineIndex = sdpMLineIndex
    }

    /// It names a relay, and not this device or its network.
    var isRelayed: Bool {
        let words = candidate.split(separator: " ")
        guard let type = words.firstIndex(of: "typ"), type + 1 < words.count else { return false }
        return words[type + 1] == "relay"
    }

    public var description: String { "IceCandidate(redacted)" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// Packs session data the way upstream's apps do: JSON, compressed with LZString, as Base64.
enum CallCodec {
    /// UTF-16 units. A real session has a few thousand, and a short text can unpack to millions.
    static let limit = 1 << 20

    static func pack(_ value: some Encodable) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let json = try? encoder.encode(value) else {
            preconditionFailure("session data is plain strings and numbers")
        }
        return LZString.compress(String(decoding: json, as: UTF8.self))
    }

    static func unpack<Value: Decodable>(
        _ text: String, as type: Value.Type = Value.self
    )
        -> Value?
    {
        guard let json = LZString.decompress(text, limit: limit) else { return nil }
        return try? JSONDecoder().decode(type, from: Data(json.utf8))
    }

    static func session(
        _ description: SessionDescription, _ candidates: [IceCandidate]
    ) -> CallSession {
        CallSession(rtcSession: pack(description), rtcIceCandidates: pack(candidates))
    }
}

/// The Base64 form of LZString, a dictionary compression over UTF-16 units that also stores each
/// new unit in the stream. Bits of every number go lowest first.
enum LZString {
    private static let alphabet = Array(
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)
    private static let padding = UInt8(ascii: "=")
    private static let values: [UInt8: Int] = Dictionary(
        uniqueKeysWithValues: alphabet.enumerated().map { ($1, $0) })
    private static let bitsPerCharacter = 6

    /// The first three codes are not phrases.
    private enum Marker {
        static let byte = 0
        static let unit = 1
        static let end = 2
        static let count = 3
    }

    private struct Writer {
        var output: [UInt8] = []
        private var pending = 0
        private var count = 0

        mutating func write(_ value: Int, bits: Int) {
            for shift in 0..<bits {
                pending = pending << 1 | (value >> shift) & 1
                count += 1
                if count == bitsPerCharacter { flush() }
            }
        }

        /// The last character always follows, even when it holds nothing but zeros.
        mutating func finish() {
            pending <<= bitsPerCharacter - count
            flush()
            while output.count % 4 != 0 { output.append(padding) }
        }

        private mutating func flush() {
            output.append(alphabet[pending])
            (pending, count) = (0, 0)
        }
    }

    private struct Reader {
        private let input: [Int]
        private var position = 0

        init?(_ text: String) {
            var input: [Int] = []
            for byte in text.utf8 where byte != padding {
                guard let value = values[byte] else { return nil }
                input.append(value)
            }
            self.input = input
        }

        /// Nil after the end.
        mutating func read(bits: Int) -> Int? {
            guard position + bits <= input.count * bitsPerCharacter else { return nil }
            var value = 0
            for shift in 0..<bits {
                let (index, offset) = position.quotientAndRemainder(
                    dividingBy: bitsPerCharacter)
                value |= ((input[index] >> (bitsPerCharacter - 1 - offset)) & 1) << shift
                position += 1
            }
            return value
        }
    }

    /// Codes get one bit longer each time their number doubles.
    private struct Width {
        var bits: Int
        private var left: Int

        init(bits: Int) {
            self.bits = bits
            left = 1 << (bits - 1)
        }

        mutating func count() {
            left -= 1
            guard left == 0 else { return }
            left = 1 << bits
            bits += 1
        }
    }

    static func compress(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        var writer = Writer()
        var width = Width(bits: 2)
        var codes: [[UInt16]: Int] = [:]
        var unwritten: Set<UInt16> = []
        var next = Marker.count
        var phrase: [UInt16] = []

        func emit() {
            if phrase.count == 1, unwritten.remove(phrase[0]) != nil {
                let isByte = phrase[0] < 256
                writer.write(isByte ? Marker.byte : Marker.unit, bits: width.bits)
                writer.write(Int(phrase[0]), bits: isByte ? 8 : 16)
                width.count()
            } else if let code = codes[phrase] {
                writer.write(code, bits: width.bits)
            }
            width.count()
        }

        for unit in text.utf16 {
            if codes[[unit]] == nil {
                codes[[unit]] = next
                next += 1
                unwritten.insert(unit)
            }
            let longer = phrase + [unit]
            if codes[longer] != nil {
                phrase = longer
                continue
            }
            emit()
            codes[longer] = next
            next += 1
            phrase = [unit]
        }
        emit()
        writer.write(Marker.end, bits: width.bits)
        writer.finish()
        return String(decoding: writer.output, as: UTF8.self)
    }

    /// Nil for damaged text, and for more than `limit` units.
    static func decompress(_ text: String, limit: Int) -> String? {
        guard !text.isEmpty else { return "" }
        guard var reader = Reader(text) else { return nil }
        var width = Width(bits: 3)
        /// Starts with the places of the three markers.
        var phrases: [[UInt16]] = [[], [], []]
        var output: [UInt16] = []

        func unit(_ marker: Int) -> [UInt16]? {
            reader.read(bits: marker == Marker.byte ? 8 : 16).map { [UInt16($0)] }
        }

        guard let first = reader.read(bits: 2), first < Marker.end, var previous = unit(first)
        else { return nil }
        phrases.append(previous)
        output = previous
        while true {
            guard var code = reader.read(bits: width.bits) else { return nil }
            if code == Marker.end { return String(decoding: output, as: UTF16.self) }
            if code < Marker.end {
                guard let new = unit(code) else { return nil }
                code = phrases.count
                phrases.append(new)
                width.count()
            }
            let phrase: [UInt16]
            if code < phrases.count {
                phrase = phrases[code]
            } else if code == phrases.count {
                phrase = previous + [previous[0]]
            } else {
                return nil
            }
            guard output.count + phrase.count <= limit else { return nil }
            output += phrase
            phrases.append(previous + [phrase[0]])
            width.count()
            previous = phrase
        }
    }
}
