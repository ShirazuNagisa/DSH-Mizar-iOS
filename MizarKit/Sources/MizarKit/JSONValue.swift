//
//  JSONValue.swift
//  MizarKit
//
//  A `Codable` representation of arbitrary JSON.
//
//  The Mizar protocol is deliberately open in one direction: a server frame's
//  payload depends on its method, and a client must be able to receive a frame
//  it does not yet understand (a newer host, a method added after this build)
//  without failing to decode the envelope. So the envelope decodes into typed
//  fields plus `JSONValue` payloads, and only the methods that know their own
//  shape decode further.
//

import Foundation

/// Any JSON value.
///
/// Integers are kept as ``Int64`` rather than ``Double``. A JSON number above
/// `2^53` (OpenCode's `seq` is `epoch_ms * 1_000_000 + rank`) is not an exact
/// `Double`, and rounding it makes two records in the same millisecond share
/// one id. `Bool` is still tried first so `true` is never read as `1`.
public enum JSONValue: Codable, Sendable {
    case null
    case bool(Bool)
    case integer(Int64)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .integer(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "not a JSON value",
            )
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

extension JSONValue: Equatable {
    /// `.integer(42)` compares equal to `.number(42)`. A value decoded after
    /// this change and a fixture still written as `.number` are the same JSON
    /// integer. A fraction, a non-finite number, or an integer `Double` cannot
    /// hold exactly does not compare equal.
    public static func == (lhs: JSONValue, rhs: JSONValue) -> Bool {
        switch (lhs, rhs) {
        case (.null, .null):
            return true
        case (.bool(let left), .bool(let right)):
            return left == right
        case (.integer(let left), .integer(let right)):
            return left == right
        case (.number(let left), .number(let right)):
            return left == right
        case (.integer(let integer), .number(let number)),
             (.number(let number), .integer(let integer)):
            return number.isFinite && number.rounded() == number && Int64(exactly: number) == integer
        case (.string(let left), .string(let right)):
            return left == right
        case (.array(let left), .array(let right)):
            return left == right
        case (.object(let left), .object(let right)):
            return left == right
        default:
            return false
        }
    }
}

// MARK: - Reading

extension JSONValue {
    /// The value as a string, or `nil` when it is another type.
    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    /// The value as a number, or `nil` when it is another type.
    ///
    /// An integer is widened to `Double`. That loses precision above `2^53`;
    /// readers of a log position want ``intValue``.
    public var numberValue: Double? {
        switch self {
        case .integer(let value): Double(value)
        case .number(let value): value
        default: nil
        }
    }

    /// The value as an integer, or `nil` when it is not an integral number.
    public var intValue: Int? {
        switch self {
        case .integer(let value):
            // Same overflow policy as the `Double` arm: a magnitude `Int`
            // cannot hold is an unreadable field, not a trap.
            return Int(exactly: value)
        case .number(let value):
            guard value.isFinite else { return nil }
            let rounded = value.rounded()
            guard rounded == value else { return nil }
            // `Int(_:)` traps on a magnitude `Int` cannot hold -- and a record whose
            // position or turn is `1e300` is malformed, not a position. `nil` here
            // is the answer every reader of this property already handles, so a
            // bad record costs one unreadable field rather than the process.
            return Int(exactly: rounded)
        default:
            return nil
        }
    }

    /// The value as a boolean, or `nil` when it is another type.
    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    /// The value as an array, or `nil` when it is another type.
    public var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    /// The value as an object, or `nil` when it is another type.
    public var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    /// A member of an object value.
    ///
    /// Returns `nil` for anything that is not an object, which makes chained
    /// reads safe: `frame.result?["stats"]?["cacheHit"]?["displayPercent"]`
    /// yields `nil` at any point rather than trapping.
    ///
    /// - Parameter key: the member name.
    /// - Returns: the member, or `nil`.
    public subscript(key: String) -> JSONValue? {
        guard case .object(let members) = self else { return nil }
        return members[key]
    }

    /// The value re-encoded as JSON data.
    ///
    /// Used to decode a payload into a typed model without a second wire trip:
    /// the envelope already holds the exact bytes' worth of structure.
    ///
    /// - Returns: the encoded data.
    /// - Throws: when the value cannot be encoded, which for a decoded
    ///   `JSONValue` cannot happen.
    public func encoded() throws -> Data {
        try JSONEncoder().encode(self)
    }

    /// Decode this value into a typed model.
    ///
    /// - Parameter type: the model to decode.
    /// - Returns: the decoded model.
    /// - Throws: `DecodingError` when the shape does not match.
    public func decoded<T: Decodable>(as type: T.Type) throws -> T {
        try JSONDecoder().decode(type, from: try encoded())
    }
}
