//
//  RemoteJSONValue.swift
//  PieCore
//
//  Platform-independent lossless JSON value used across Remote Gateway REST/WS
//  envelopes so evolving `pi-rpc` frames pass through untouched on macOS & iOS.
//

import Foundation

public enum RemoteJSONValue: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([RemoteJSONValue])
    case object([String: RemoteJSONValue])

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
        } else if let value = try? container.decode([RemoteJSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: RemoteJSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported RemoteJSONValue"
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

public extension RemoteJSONValue {
    var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    var doubleValue: Double? {
        if case .number(let value) = self { return value }
        return nil
    }

    var intValue: Int? {
        guard let value = doubleValue else { return nil }
        return Int(value)
    }

    var arrayValue: [RemoteJSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    var objectValue: [String: RemoteJSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    subscript(key: String) -> RemoteJSONValue? {
        guard case .object(let map) = self, let value = map[key], !value.isNull else {
            return nil
        }
        return value
    }

    func string(_ key: String) -> String? { self[key]?.stringValue }
    func bool(_ key: String) -> Bool? { self[key]?.boolValue }
    func int(_ key: String) -> Int? { self[key]?.intValue }
    func double(_ key: String) -> Double? { self[key]?.doubleValue }
    func object(_ key: String) -> RemoteJSONValue? {
        guard case .object = self[key] else { return nil }
        return self[key]
    }
    func array(_ key: String) -> [RemoteJSONValue]? { self[key]?.arrayValue }

    func encodedData(prettyPrinted: Bool = false) throws -> Data {
        let encoder = JSONEncoder()
        if prettyPrinted {
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        }
        return try encoder.encode(self)
    }

    static func decode(from data: Data) throws -> RemoteJSONValue {
        try JSONDecoder().decode(RemoteJSONValue.self, from: data)
    }
}
