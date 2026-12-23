//
//  JSONValue.swift
//  PieCore
//
//  A permissive, lossless JSON representation shared across Pi RPC, Remote
//  Gateway REST/WS envelopes, and session JSONL parsing on macOS and iOS.
//
//  `Codable` conformance exists for small, shallow stores. For RPC, session,
//  and remote gateway payloads, prefer `JSONCoding.decode` / `JSONValue.decode`
//  and `JSONScanner.serialize`, which use an explicit heap stack and never
//  overflow the call stack on deep session trees.
//

import Foundation

public typealias RemoteJSONValue = JSONValue

public enum JSONValue: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .number(Double(value))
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
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .number(let value):
            if value.rounded() == value, abs(value) < 9_007_199_254_740_992 {
                try container.encode(Int64(value))
            } else {
                try container.encode(value)
            }
        case .string(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        }
    }
}

// MARK: - Typed access

public extension JSONValue {
    var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var doubleValue: Double? {
        switch self {
        case .number(let value): return value
        case .string(let value): return Double(value)
        default: return nil
        }
    }

    var intValue: Int? {
        guard let double = doubleValue else { return nil }
        return Int(double)
    }

    var boolValue: Bool? {
        switch self {
        case .bool(let value): return value
        case .number(let value): return value != 0
        default: return nil
        }
    }

    var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    /// `nil` when the key is absent or explicitly null.
    subscript(key: String) -> JSONValue? {
        guard case .object(let dictionary) = self else { return nil }
        guard let value = dictionary[key], !value.isNull else { return nil }
        return value
    }

    func string(_ key: String) -> String? { self[key]?.stringValue }
    func int(_ key: String) -> Int? { self[key]?.intValue }
    func double(_ key: String) -> Double? { self[key]?.doubleValue }
    func bool(_ key: String) -> Bool? { self[key]?.boolValue }
    func array(_ key: String) -> [JSONValue]? { self[key]?.arrayValue }
    func object(_ key: String) -> JSONValue? {
        guard case .object = self[key] else { return nil }
        return self[key]
    }

    var compactDescription: String {
        compactDescription(depth: 0)
    }

    private func compactDescription(depth: Int) -> String {
        guard depth < 64 else { return "…" }
        switch self {
        case .null: return "null"
        case .bool(let value): return value ? "true" : "false"
        case .number(let value):
            if value.rounded() == value, abs(value) < 9_007_199_254_740_992 {
                return String(Int64(value))
            }
            return String(value)
        case .string(let value): return value
        case .array(let value):
            return "[" + value.map { $0.compactDescription(depth: depth + 1) }.joined(separator: ", ") + "]"
        case .object(let value):
            let keys = value.keys.sorted()
            let body = keys.map { "\($0): \(value[$0]!.compactDescription(depth: depth + 1))" }
            return "{" + body.joined(separator: ", ") + "}"
        }
    }

    var prettyDescription: String {
        JSONScanner.serialize(self, pretty: true)
    }

    /// Encodes using the iterative `JSONScanner` writer (stack-safe for deep payloads).
    func encodedData(prettyPrinted: Bool = false) throws -> Data {
        Data(JSONScanner.serialize(self, pretty: prettyPrinted).utf8)
    }

    /// Decodes using the iterative `JSONScanner` parser (stack-safe for deep payloads).
    static func decode(from data: Data) throws -> JSONValue {
        try JSONCoding.decode(data)
    }
}

// MARK: - Encoding helpers

public enum JSONCoding {
    public static func decode(_ data: Data) throws -> JSONValue {
        try JSONScanner.parse(data)
    }

    public static func line(_ value: JSONValue) throws -> Data {
        var data = Data(JSONScanner.serialize(value).utf8)
        data.append(0x0A)
        return data
    }
}
