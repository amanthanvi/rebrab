//
//  TemporaryPosition.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// A single reversible change of rank for a menu opened from a concealed section.
/// The journal also records the normal before/after values for Restore Original Layout.
public struct TemporaryPosition: Codable, Sendable, Equatable {
    public let id: UUID
    public let name: String
    public let before: [String: Double]
    public let placed: Double
    /// The app's canonical identifier, for matching the press and a later user drag.
    public let identifier: String?
    /// Only drawn keys are renumbered by MenuBarAgent. An undrawn key can keep a
    /// stale distance on the other side of the presented item.
    private let drawn: Set<String>?

    public var key: ItemKey { ItemKey(name) }
    public var move: PositionChange { PositionChange(key: key, from: before[name], to: placed) }

    public static func canPlace(_ key: ItemKey) -> Bool {
        guard case let .status(location, title) = key else { return false }
        return !title.isEmpty && !location.isEmpty && !location.hasPrefix("com.apple.")
            && ItemKey(key.rawValue) == key && !key.isPositionallyNamed
    }

    /// A move may touch only a stable, named third-party item. Skip ties, a missing
    /// pinned floor, a crowded gap requiring a respace and an item already at that edge.
    public init?(
        key: ItemKey, edge: Placement, table: PositionTable, identifier: String? = nil, drawn: Set<ItemKey>? = nil
    ) {
        guard Self.canPlace(key), table[.clock] != nil, table.keys.contains(where: \.isControlCenter),
              let original = table[key], original > table.floor,
              !table.leftToRight.contains(where: { $0.key != key && $0.value == original })
        else { return nil }
        let order = table.leftToRight.filter { $0.value > table.floor && !$0.key.isPinned }.map(\.key)
        guard let anchor = edge == .before ? order.first : order.last, anchor != key,
              let plan = try? PositionPlanner.move(key, edge, anchor, in: table),
              plan.count == 1, plan[0].key == key, let target = plan[0].to, target != original
        else { return nil }
        self.id = UUID()
        self.name = key.rawValue
        self.before = table.raw.compactMapValues(\.number)
        self.placed = target
        self.identifier = identifier
        self.drawn = drawn.map { Set($0.map(\.rawValue)) }
    }

    public var originalTable: PositionTable { PositionTable(raw: before.mapValues(PlistValue.real)) }

    /// A changed distance still belongs to this move if the item is at the
    /// chosen edge among the same drawn neighbours. A drag to another seat wins.
    private func holdsEdge(in current: PositionTable) -> Bool {
        guard let now = current[key], now > current.floor else { return false }
        let anchors = (drawn ?? Set(before.keys)).map(ItemKey.init).filter {
            $0 != key && !$0.isPinned && current[$0] != nil && before[$0.rawValue] != nil
        }
        guard !anchors.isEmpty, let previous = before[name] else { return false }
        return anchors.allSatisfy { anchor in
            guard let distance = current[anchor] else { return false }
            return placed > previous ? now > distance : now < distance
        }
    }

    /// Count the presented item too. A renumber can change its distance and just
    /// one neighbour's. A single other change alone may be a user drag. Compare
    /// distances numerically since the journal normalizes integer values to doubles.
    private func renumberedScope(in current: PositionTable, original: PositionTable) -> Set<ItemKey>? {
        let expected = original.applying([move])
        let scope = Set(expected.keys.filter {
            !$0.isPinned && current[$0] != nil && ($0 == key || drawn?.contains($0.rawValue) != false)
        })
        guard scope.count(where: { current[$0] != expected[$0] }) >= 2 else { return nil }
        // New, departed and undrawn entries can have unrelated or stale distances.
        let excluded = Set(current.keys).union(expected.keys).subtracting(scope)
        return current.hasSameRanks(as: expected, excluding: excluded) ? scope : nil
    }

    /// Leave any later user edits alone and never re-create a vanished key.
    public func restoration(in current: PositionTable) throws -> [PositionChange] {
        let original = originalTable
        guard Self.canPlace(key), let previous = original[key], let now = current[key],
              now == placed || holdsEdge(in: current)
        else { return [] }
        let scope = renumberedScope(in: current, original: original)
        guard let seat = original.neighbours(of: key, among: scope ?? Set(current.keys)) else { throw PlanError.unknownKey(key) }
        let exact = PositionChange(key: key, from: now, to: previous)
        let free = previous > current.floor && !current.leftToRight.contains { $0.key != key && $0.value == previous }
        if free, scope == nil || current.applying([exact]).holdsRank(of: key, left: seat.left, right: seat.right) {
            return now == previous ? [] : [exact]
        }
        guard let anchor = seat.right ?? seat.left else { throw PlanError.unknownKey(key) }
        let changes = try PositionPlanner.move(key, seat.right == nil ? .after : .before, anchor, in: current)
        guard changes.allSatisfy({ $0.key == key }) else { throw PlanError.noRoom(key, lower: current.floor, upper: previous) }
        return changes
    }
}

extension Journal {
    /// A later Layout, Organize or profile edit supersedes the marker by writing
    /// the same key. Never restore an older write through that edit.
    public var pendingPosition: TemporaryPosition? {
        for (name, entry) in table.touched {
            guard let write = entry.writes.last, let pending = write.placement,
                  pending.name == name, write.temporary == true,
                  pending.before[name] == write.previous?.number, pending.placed == write.written?.number
            else { continue }
            return pending
        }
        return nil
    }

    public mutating func markTemporaryPosition(_ position: TemporaryPosition) {
        guard var entry = table.touched[position.name], let index = entry.writes.indices.last else { return }
        entry.writes[index].temporary = true
        entry.writes[index].placement = position
        table.touched[position.name] = entry
    }

    public mutating func finishTemporaryPosition(_ position: TemporaryPosition) {
        guard pendingPosition == position, var entry = table.touched[position.name] else { return }
        entry.writes.removeLast()
        if entry.writes.isEmpty {
            removeTable(keys: [position.name])
        } else {
            table.touched[position.name] = entry
        }
    }
}
