//
//  TriggerHoldSnapshot.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// One Triggers registration. Its original absolute deadline is in system-wide continuous nanoseconds,
/// including sleep. An untimed registration has no deadline.
public struct TriggerHoldDescriptor: Equatable, Sendable {
    public enum Key: Hashable, Sendable {
        case hiddenSection
        /// Use the full live item ID, including any instance suffix. The host checks app-specific canonicalization.
        case item(String)
    }

    public let key: Key
    public let expiresAtNanoseconds: UInt64?

    public init(key: Key, expiresAtNanoseconds: UInt64? = nil) {
        // The stores compare Swift strings. Give canonically equivalent strings one spelling on the wire.
        switch key {
        case .hiddenSection: self.key = .hiddenSection
        case let .item(id): self.key = .item(id.precomposedStringWithCanonicalMapping)
        }
        self.expiresAtNanoseconds = expiresAtNanoseconds
    }

    fileprivate func isLive(at now: UInt64) -> Bool {
        expiresAtNanoseconds.map { now < $0 } ?? true
    }

    fileprivate func endsBefore(_ other: Self) -> Bool {
        guard let expiry = expiresAtNanoseconds else { return false }
        return other.expiresAtNanoseconds.map { expiry < $0 } ?? true
    }

    fileprivate func precedes(_ other: Self) -> Bool {
        switch (key, other.key) {
        case (.hiddenSection, .item): true
        case let (.item(lhs), .item(rhs)): lhs.utf8.lexicographicallyPrecedes(rhs.utf8)
        default: false
        }
    }

    // A row is [item-id or "hidden", decimal deadline or "noContinuousDeadline"]. Strings keep every
    // bit of UInt64 and exclude fractional numbers. The untimed marker is as wide as UInt64.max in
    // decimal, so replacing any deadline with an earlier one can never grow the acknowledgment.
    private static let untimed = "noContinuousDeadline"

    private var wireID: String {
        switch key {
        case .hiddenSection: "hidden"
        case let .item(id): id
        }
    }

    fileprivate var row: [String] {
        [wireID, expiresAtNanoseconds.map(String.init) ?? Self.untimed]
    }

    fileprivate var isValid: Bool {
        switch key {
        case .hiddenSection: true
        // MenuBarItemTag.tagIdentifier always includes a colon. Its namespace may be an app name,
        // and its title may be empty or contain whitespace. The snapshot byte budget bounds both.
        case let .item(id): id.utf8.contains(UInt8(ascii: ":"))
        }
    }

    fileprivate init(from rows: inout UnkeyedDecodingContainer) throws {
        var row = try rows.nestedUnkeyedContainer()
        let id = try row.decode(String.self)
        let deadline = try row.decode(String.self)
        guard row.isAtEnd, deadline.utf8.count <= Self.untimed.utf8.count else { throw InvalidHoldSnapshot.malformed }
        let expiry = UInt64(deadline)
        guard deadline == Self.untimed || expiry.map(String.init) == deadline else { throw InvalidHoldSnapshot.malformed }
        self.init(key: id == "hidden" ? .hiddenSection : .item(id), expiresAtNanoseconds: expiry)
        guard isValid, wireID.utf8.elementsEqual(id.utf8) else { throw InvalidHoldSnapshot.malformed }
    }
}

private enum InvalidHoldSnapshot: Error {
    case malformed, oversized
}

/// The same inline JSON array carries the desired set and the retained subset. Both belong to one
/// authenticated Triggers sender. The enclosing frame owns the session, epoch, revision and line limit.
public struct TriggerHoldSnapshot: Codable, Equatable, Sendable {
    public static let maximumBytes = 12_288
    public let holds: [TriggerHoldDescriptor]

    /// Makes an exact snapshot from local registrations. Invalid keys, duplicates and overflow fail the whole set.
    public init(_ holds: [TriggerHoldDescriptor]) throws {
        guard holds.allSatisfy(\.isValid), Set(holds.map(\.key)).count == holds.count else { throw InvalidHoldSnapshot.malformed }
        self.holds = holds.sorted { $0.precedes($1) }
        guard try JSONEncoder().encode(self).count <= Self.maximumBytes else { throw InvalidHoldSnapshot.oversized }
    }

    /// For a standalone array, check the raw bytes as well as the canonical size checked inside a frame.
    public init(canonicalJSON data: Data) throws {
        guard data.count <= Self.maximumBytes else { throw InvalidHoldSnapshot.oversized }
        self = try JSONDecoder().decode(Self.self, from: data)
        guard try JSONEncoder().encode(self) == data else { throw InvalidHoldSnapshot.malformed }
    }

    public func encode(to encoder: Encoder) throws {
        var rows = encoder.unkeyedContainer()
        for hold in holds { try rows.encode(hold.row) }
    }

    public init(from decoder: Decoder) throws {
        var rows = try decoder.unkeyedContainer()
        var decoded: [TriggerHoldDescriptor] = []
        var budget = Budget()
        while !rows.isAtEnd {
            let hold = try TriggerHoldDescriptor(from: &rows)
            if let previous = decoded.last, !previous.precedes(hold) { throw InvalidHoldSnapshot.malformed }
            guard try budget.admit(hold) else { throw InvalidHoldSnapshot.oversized }
            decoded.append(hold)
        }
        holds = decoded
    }

    /// Merge live local owners of a key by latest deadline, with untimed winning. Give live registrations
    /// first choice, then consider new keys in wire order. Omitted keys failed the item identifier
    /// limits or did not fit. Keep them for the editor and reconsider them when capacity changes.
    public static func select(
        _ eligible: [TriggerHoldDescriptor],
        retaining existing: Self,
        at now: UInt64
    ) throws -> (snapshot: Self, omitted: [TriggerHoldDescriptor.Key]) {
        let live = eligible.filter { $0.isLive(at: now) }
        let desired = Dictionary(live.map { ($0.key, $0) }, uniquingKeysWith: { $0.endsBefore($1) ? $1 : $0 })
        let registered = Set(existing.holds.filter { $0.isLive(at: now) }.map(\.key))
        let candidates = desired.values.sorted { lhs, rhs in
            let retained = registered.contains(lhs.key)
            return retained == registered.contains(rhs.key) ? lhs.precedes(rhs) : retained
        }
        var budget = Budget()
        var selected: [TriggerHoldDescriptor] = []
        var omitted: [TriggerHoldDescriptor.Key] = []
        for hold in candidates {
            if hold.isValid, try budget.admit(hold) {
                selected.append(hold)
            } else {
                omitted.append(hold.key)
            }
        }
        return (try Self(selected), omitted)
    }

    /// The host supplies MenuBarItemTag.canonicalPersistentIdentifier, as for hold and release URLs.
    /// Validate even unregistered keys before accepting this revision. Return only live registrations
    /// with the earlier of the two deadlines. Only a separately authorized request can add or extend one.
    public func retained(
        from existing: Self,
        at now: UInt64,
        canonicalItemID: (String) -> String
    ) throws -> Self {
        let registered = Dictionary(uniqueKeysWithValues: existing.holds.map { ($0.key, $0) })
        let kept = try holds.compactMap { desired -> TriggerHoldDescriptor? in
            if case let .item(id) = desired.key, canonicalItemID(id) != id { throw InvalidHoldSnapshot.malformed }
            guard let current = registered[desired.key] else { return nil }
            let earlier = desired.endsBefore(current) ? desired : current
            return earlier.isLive(at: now) ? earlier : nil
        }
        return try Self(kept)
    }

    private struct Budget {
        private var used = 2 // Array brackets.
        private let encoder = JSONEncoder()

        mutating func admit(_ hold: TriggerHoldDescriptor) throws -> Bool {
            let bytes = try encoder.encode(hold.row).count + (used == 2 ? 0 : 1)
            guard bytes <= maximumBytes - used else { return false }
            used += bytes
            return true
        }
    }
}
