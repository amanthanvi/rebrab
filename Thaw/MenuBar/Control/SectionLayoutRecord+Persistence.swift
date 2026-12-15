//
//  SectionLayoutRecord+Persistence.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// How the section layout record is stored (#474): JSON under `RebrabSectionLayoutRecord`, with its format version beside
/// the record's own fields. A record this build can't read stays as it is: the section controller holds it
/// (RebrabSectionController+RecordHold), and `save` never writes over it unless Set Aside has copied it first.
extension SectionLayoutRecord {
    nonisolated static let defaultsKey = "RebrabSectionLayoutRecord"

    /// The record's format. A later build raises it for any change an older build would lose by decoding the record and
    /// saving it back, additive fields included: an older build drops a field it doesn't know at its next save. Only a
    /// change every older build reads and writes back whole may keep it. A record without the key is version 1, and
    /// builds before #474 skip the key.
    nonisolated static let formatVersion = 1

    /// What the key holds.
    nonisolated enum LoadState: Equatable, Sendable {
        case absent
        case loaded(SectionLayoutRecord)
        /// A newer version of Rebrab saved it: its format version is above this build's.
        case newerVersion(Int)
        /// It can't be read: not data, broken, or a shape this build doesn't know. A newer version may have saved it.
        case unreadable

        var record: SectionLayoutRecord? {
            if case let .loaded(record) = self { return record }
            return nil
        }

        /// Whether the stored value can't be read and must stay as it is.
        var isHeld: Bool {
            switch self {
            case .newerVersion, .unreadable: true
            case .absent, .loaded: false
            }
        }
    }

    nonisolated static func loadState(from defaults: UserDefaults) -> LoadState {
        loadState(of: defaults.object(forKey: defaultsKey))
    }

    nonisolated static func loadState(of stored: Any?) -> LoadState {
        guard let stored else { return .absent }
        guard let data = stored as? Data else { return .unreadable }
        if let version = storedVersion(in: data), version > formatVersion { return .newerVersion(version) }
        guard let record = try? JSONDecoder().decode(SectionLayoutRecord.self, from: data) else { return .unreadable }
        return .loaded(record)
    }

    /// The record, or nil when there's none or it can't be read.
    nonisolated static func load(from defaults: UserDefaults) -> SectionLayoutRecord? {
        loadState(from: defaults).record
    }

    /// Saves the record with its version. Refuses, returning false, when the key holds a value this build mustn't write
    /// over (`mayReplace`), unless the save is Set Aside's own, made once its copy was read back (`replacingHeld`).
    @discardableResult
    func save(to defaults: UserDefaults, replacingHeld: Bool = false) -> Bool {
        if !replacingHeld, let stored = defaults.object(forKey: Self.defaultsKey), !Self.mayReplace(stored) {
            return false
        }
        guard let data = try? JSONEncoder().encode(Versioned(record: self)) else { return false }
        defaults.set(data, forKey: Self.defaultsKey)
        return true
    }

    /// The store's backstop, on every save, so it stays cheap: no decode, only the value's type, that it looks like a JSON
    /// object, and the version it names. A held controller saves nothing anyway (RebrabSectionController+RecordHold); this
    /// covers any other writer, and a newer build's record written while this one runs.
    nonisolated static func mayReplace(_ stored: Any) -> Bool {
        guard let data = stored as? Data, data.first(where: { !Self.isJSONSpace($0) }) == UInt8(ascii: "{") else { return false }
        return (storedVersion(in: data) ?? formatVersion) <= formatVersion
    }

    /// The top-level `"version"` the bytes name, read without decoding them: one pass that tracks strings and nesting, so
    /// only a key of the outermost object counts, whatever an item's name spells. Nil when there's none, or it isn't a
    /// whole number.
    nonisolated static func storedVersion(in data: Data) -> Int? {
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Int? in
            let key = "version".utf8
            var depth = 0, index = 0, stringStart = 0
            var inString = false, escaped = false
            while index < bytes.count {
                let byte = bytes[index]
                if inString {
                    if escaped {
                        escaped = false
                    } else if byte == UInt8(ascii: "\\") {
                        escaped = true
                    } else if byte == UInt8(ascii: "\"") {
                        inString = false
                        // Only the outermost object's key: a value spelled "version" has no colon after it, so the scan
                        // goes on.
                        if depth == 1, bytes[stringStart ..< index].elementsEqual(key), let colon = colon(after: index, in: bytes) {
                            return number(afterColonAt: colon, in: bytes)
                        }
                    }
                } else if byte == UInt8(ascii: "\"") {
                    inString = true
                    stringStart = index + 1
                } else if byte == UInt8(ascii: "{") || byte == UInt8(ascii: "[") {
                    depth += 1
                } else if byte == UInt8(ascii: "}") || byte == UInt8(ascii: "]") {
                    depth -= 1
                }
                index += 1
            }
            return nil
        }
    }

    /// Where the colon after the string closing at quote is: nil when the string isn't a key.
    private nonisolated static func colon(after quote: Int, in bytes: UnsafeRawBufferPointer) -> Int? {
        var index = quote + 1
        while index < bytes.count, isJSONSpace(bytes[index]) { index += 1 }
        return index < bytes.count && bytes[index] == UInt8(ascii: ":") ? index : nil
    }

    /// The whole number after the key's colon: nil when its value doesn't start with a digit.
    private nonisolated static func number(afterColonAt colon: Int, in bytes: UnsafeRawBufferPointer) -> Int? {
        var index = colon + 1
        while index < bytes.count, isJSONSpace(bytes[index]) { index += 1 }
        var value = 0, digits = 0
        while index < bytes.count, (UInt8(ascii: "0") ... UInt8(ascii: "9")).contains(bytes[index]), digits < 9 {
            value = value * 10 + Int(bytes[index] - UInt8(ascii: "0"))
            digits += 1
            index += 1
        }
        guard digits > 0 else { return nil }
        // Ten digits or more: past any version this build could know.
        let more = index < bytes.count && (UInt8(ascii: "0") ... UInt8(ascii: "9")).contains(bytes[index])
        return more ? Int.max : value
    }

    private nonisolated static func isJSONSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09
    }

    /// The record's own fields with the version beside them, in one JSON object: a second keyed container on the same
    /// encoder adds to the object the record's synthesized encoding wrote.
    private nonisolated struct Versioned: Encodable {
        let record: SectionLayoutRecord

        func encode(to encoder: any Encoder) throws {
            try record.encode(to: encoder)
            var container = encoder.container(keyedBy: SectionLayoutRecordVersionKey.self)
            try container.encode(SectionLayoutRecord.formatVersion, forKey: .version)
        }
    }
}

/// The key the record's format version is written under, beside its own fields.
private nonisolated enum SectionLayoutRecordVersionKey: String, CodingKey {
    case version
}
