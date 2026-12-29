// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// JSON that passes through this app, from one core reply into a later command. Records that the user
/// edits keep this form, so fields this app does not know are sent back unchanged.
public enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case integer(Int64)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() {
            self = .null
        } else if let bool = try? value.decode(Bool.self) {
            self = .bool(bool)
        } else if let integer = try? value.decode(Int64.self) {
            self = .integer(integer)
        } else if let number = try? value.decode(Double.self) {
            self = .number(number)
        } else if let string = try? value.decode(String.self) {
            self = .string(string)
        } else if let array = try? value.decode([JSONValue].self) {
            self = .array(array)
        } else {
            self = .object(try value.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

extension JSONValue {
    /// A field of an object. Nil and JSON null read the same, and setting nil removes the field.
    public subscript(key: String) -> JSONValue? {
        get {
            guard case .object(let fields) = self, let value = fields[key], value != .null else {
                return nil
            }
            return value
        }
        set {
            var fields =
                if case .object(let fields) = self { fields } else { [String: JSONValue]() }
            fields[key] = newValue
            self = .object(fields)
        }
    }

    subscript(key: String, default fallback: Bool) -> Bool {
        get { self[key]?.bool ?? fallback }
        set { self[key] = .bool(newValue) }
    }

    subscript(key: String, default fallback: Int) -> Int {
        get { self[key]?.int ?? fallback }
        set { self[key] = .integer(Int64(newValue)) }
    }

    subscript(key: String, default fallback: String) -> String {
        get { self[key]?.string ?? fallback }
        set { self[key] = .string(newValue) }
    }

    /// A value newer than this app reads as `fallback` and stays as it is until someone edits it.
    subscript<Value: RawRepresentable<String>>(key: String, default fallback: Value) -> Value {
        get { self[key]?.string.flatMap(Value.init) ?? fallback }
        set { self[key] = .string(newValue.rawValue) }
    }

    var bool: Bool? { if case .bool(let value) = self { value } else { nil } }
    var string: String? { if case .string(let value) = self { value } else { nil } }
    var array: [JSONValue]? { if case .array(let value) = self { value } else { nil } }
    var int: Int? {
        switch self {
        case .integer(let value): Int(exactly: value)
        case .number(let value): Int(exactly: value)
        default: nil
        }
    }
}
