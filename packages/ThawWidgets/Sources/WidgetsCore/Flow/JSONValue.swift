//
//  JSONValue.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Any JSON, kept as it was read. A widget saved by a newer Rebrab can hold node types and fields
/// this version doesn't know; carrying them as JSONValue lets a save write them back unchanged.
enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = try .object(container.decode([String: JSONValue].self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case let .bool(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .string(value): try container.encode(value)
        case let .array(value): try container.encode(value)
        case let .object(value): try container.encode(value)
        }
    }

    /// Encodes any value as JSON.
    init(encoding value: some Encodable) throws {
        self = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
    }

    /// Decodes settings on top of their defaults: a field that is missing keeps its default, and a
    /// field this version doesn't know is ignored. That is what lets a later version add a field
    /// without a migration. A value of the wrong type gives the defaults back whole.
    static func settings<T: Codable>(_ json: JSONValue?, defaults: T) -> T {
        guard case let .object(given)? = json,
              case var .object(merged)? = try? JSONValue(encoding: defaults)
        else { return defaults }
        merged.merge(given) { _, new in new }
        guard let data = try? JSONEncoder().encode(JSONValue.object(merged)),
              let value = try? JSONDecoder().decode(T.self, from: data)
        else { return defaults }
        return value
    }
}

/// A coding key for any name, to read and write the fields a type doesn't know.
struct AnyCodingKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }

    init?(stringValue: String) {
        self.stringValue = stringValue
    }

    init?(intValue _: Int) {
        nil
    }
}

extension Decoder {
    /// Every field of the object being read except the ones named, as it was written.
    func unknownFields(excluding known: Set<String>) throws -> [String: JSONValue] {
        let container = try container(keyedBy: AnyCodingKey.self)
        var fields: [String: JSONValue] = [:]
        for key in container.allKeys where !known.contains(key.stringValue) {
            fields[key.stringValue] = try container.decode(JSONValue.self, forKey: key)
        }
        return fields
    }
}

extension Encoder {
    /// Writes fields read by unknownFields back into the object being written, never over a field
    /// the type wrote itself.
    func encodeUnknown(_ fields: [String: JSONValue], excluding known: Set<String>) throws {
        var container = container(keyedBy: AnyCodingKey.self)
        for (name, value) in fields where !known.contains(name) {
            guard let key = AnyCodingKey(stringValue: name) else { continue }
            try container.encode(value, forKey: key)
        }
    }
}

extension JSONValue {
    /// The names of the fields a settings value writes: its stored properties, which are its keys.
    static func fieldNames(of settings: some Any) -> Set<String> {
        Set(Mirror(reflecting: settings).children.compactMap(\.label))
    }
}
