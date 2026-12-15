//
//  MechanismPositionStore+Order.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarControl
import MenuBarControlCore

/// Planning a left-to-right order for a set of keys (ADR 0014, Writer).
extension MechanismPositionStore {
    /// A plan that would respace a fixed key to make room for a move: written, it would move an item the user
    /// left in macOS's overflow or hidden. Nothing is written. Respacing any other key keeps its rank, as a
    /// single move's respace does.
    struct RespacesFixedKey: Error {
        var keys: [ItemKey]
    }

    /// A plan that would move a key past one outside it against the order (passes), when even placing it next to
    /// its neighbour does. Nothing is written: a refused edit beats a wrong order.
    struct PassesOutsideKey: Error {
        var keys: [ItemKey]
    }

    /// A run of moved keys with an item the plan can't see (drawn without a known key) between it and the kept key
    /// on each side it could be placed from: either landing could pass that item. Nothing is written.
    struct PassesUnknownItem: Error {
        var keys: [ItemKey]
    }

    /// The changes that put keys in this left-to-right order without changing a fixed key. An order write changes
    /// only keys it plans, or respaces other keys keeping their rank.
    ///
    /// The fixed keys on a longest run already in the desired order stay as anchors. The other fixed keys are
    /// out of order between themselves (macOS arranges its overflow); they are dropped from the order, neither
    /// kept nor moved, so the rest is still placed around the anchors.
    ///
    /// The planner's plan is taken when it changes no fixed key, lands on no other key's value, and passes no
    /// key outside the plan against the order (passes). It spreads between the ordered keys alone, so where
    /// they are scattered among other items (another section's, a concealed section's, an app's Item-N keys) a
    /// value can tie or overshoot one. Where the order holds a drawn item whose key is unknown, a spread could
    /// pass it unseen, so the planner isn't asked (spreads: false).
    ///
    /// Otherwise every key the write may not move stands where it is: the fixed keys, and the order's keys
    /// outside the plan. A longest run of them already in the desired order anchors the plan; those off it
    /// leave the order, neither kept nor passed. The movable keys on a longest decreasing run through the
    /// anchors stay, and each of the others moves next to the neighbour it keeps, between it and the next value
    /// of any key in the table, so it passes nothing on the way. That plan is refused when it respaces a fixed
    /// key (RespacesFixedKey) or still passes a key outside the plan (PassesOutsideKey).
    ///
    /// - Parameters:
    ///   - members: the keys of every item in the order whose place in it can be trusted, planned or not, in the
    ///     desired order (OrderPlan.members); empty when the order is keys alone.
    ///   - spreads: whether the planner may spread values between the planned keys (OrderPlan.hasUnknownMember).
    ///   - moved: the keys an explicit edit named as moved (OrderPlan.moved); empty without a named set, as for a
    ///     profile switch or an automatic pass. With them, a kept run prefers the keys the user didn't move
    ///     (keptIndices' weights), so the edit writes what it moved; a planner plan that changes an unmoved key
    ///     when moving the moved keys alone would do is set aside for that run.
    ///   - sequence: the order's items, by place key, with nil for one drawn without a known key
    ///     (OrderPlan.sequence): the fallback places a run of moved keys from the side no such item stands on.
    ///   - seen: under drift correction, the keys it planned with; a change may pass no other key in the table
    ///     (passesUnplanned), so a planner plan that does is set aside and a fallback that does is refused.
    static func orderChanges(
        _ keys: [ItemKey],
        in table: PositionTable,
        fixed: Set<ItemKey> = [],
        members: [ItemKey] = [],
        spreads: Bool = true,
        moved: Set<ItemKey> = [],
        sequence: [ItemKey?] = [],
        seen: Set<ItemKey>? = nil
    ) throws -> [PositionChange] {
        let anchors = anchorRun(of: keys.filter(fixed.contains), in: table)
        let planned = keys.filter { !fixed.contains($0) || anchors.contains($0) }
        // A fixed key that left the plan is out of order with the anchors, so its place in the order is no help.
        let dropped = Set(keys).subtracting(planned)
        let full = members.isEmpty || !Set(keys).isSubset(of: members) ? keys : members
        if spreads,
           let changes = try? PositionPlanner.order(planned, in: table),
           !changes.contains(where: { fixed.contains($0.key) }),
           !introducesTie(changes, in: table),
           passes(changes, order: full.filter { !dropped.contains($0) }, planned: Set(planned), in: table).isEmpty,
           !movesUnmovedNeedlessly(changes, planned: planned, moved: moved, in: table),
           seen.map({ passesUnplanned(changes, planned: $0, in: table).isEmpty }) ?? true
        {
            return changes
        }
        let movable = Set(keys.filter { !fixed.contains($0) })
        let standing = full.filter { !movable.contains($0) && !$0.isPinned && table[$0] != nil }
        let standingAnchors = anchorRun(of: standing, in: table, moved: moved)
        let arranged = full.filter { !$0.isPinned && (movable.contains($0) || standingAnchors.contains($0)) }
        let changes = try orderAroundKept(arranged, in: table, fixed: standingAnchors, moved: moved, unknownBetween: unknownCounter(sequence))
        let respaced = changes.map(\.key).filter(fixed.contains)
        guard respaced.isEmpty else { throw RespacesFixedKey(keys: respaced) }
        let passed = passes(changes, order: arranged, planned: movable, in: table) + (seen.map { passesUnplanned(changes, planned: $0, in: table) } ?? [])
        guard passed.isEmpty else { throw PassesOutsideKey(keys: passed) }
        return changes
    }

    /// Counts the items without a known key strictly between two keys of sequence, in its order; nil when the
    /// sequence names none.
    static func unknownCounter(_ sequence: [ItemKey?]) -> ((ItemKey, ItemKey) -> Int)? {
        guard sequence.contains(nil) else { return nil }
        var position: [ItemKey: Int] = [:]
        for (index, key) in sequence.enumerated() {
            if let key, position[key] == nil { position[key] = index }
        }
        return { first, second in
            guard let start = position[first], let end = position[second], start < end else { return 0 }
            return sequence[(start + 1) ..< end].filter { $0 == nil }.count
        }
    }

    /// Whether changes write a key the edit didn't move although its unmoved planned keys already stand in the
    /// desired order, so moving the moved keys alone would place them.
    static func movesUnmovedNeedlessly(_ changes: [PositionChange], planned: [ItemKey], moved: Set<ItemKey>, in table: PositionTable) -> Bool {
        guard !moved.isEmpty, changes.contains(where: { !moved.contains($0.key) }) else { return false }
        let unmoved = planned.filter { !moved.contains($0) }.map { table[$0] ?? table.floor }
        return zip(unmoved, unmoved.dropFirst()).allSatisfy { $0 > $1 } && unmoved.allSatisfy { $0 > table.floor }
    }

    /// The weight a key carries in a kept run: with a named set of moved keys, an unmoved key outweighs every
    /// moved key together (count + 1 against 1), so the run keeps as many unmoved keys as it can and moves what
    /// the user moved. Without one, every key weighs 1: a longest run, as before.
    nonisolated static func runWeights(_ keys: [ItemKey], moved: Set<ItemKey>) -> [Int]? {
        moved.isEmpty ? nil : keys.map { moved.contains($0) ? 1 : keys.count + 1 }
    }

    /// The keys outside the plan that changes pass against the order: one the write flips with a changed key (the
    /// two compare one way before it and the other way after it, each at its own value then, so a respace that
    /// shifts an outside key too counts right) while the order keeps it on the side it was.
    ///
    /// Only the order's own keys count. Rebrab's sections are assignments, so the order (one section's) is the
    /// side of the divider: another section's keys aren't in it, and passing one is no change to this order.
    /// An app's Item-N keys count at their items' places, even though neither can be written for certain. A
    /// hidden item whose place in the order is a guess isn't in it either (OrderPlan.members).
    static func passes(_ changes: [PositionChange], order: [ItemKey], planned: Set<ItemKey>, in table: PositionTable) -> [ItemKey] {
        let index = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let outside = order.filter { !planned.contains($0) && !$0.isPinned }
        let after = table.applying(changes)
        var passed: [ItemKey] = []
        for change in changes {
            guard let at = index[change.key], let from = change.from, let to = change.to else { continue }
            for key in outside where key != change.key {
                guard let before = table[key], let now = after[key], let keyAt = index[key], (from > before) != (to > now) else { continue }
                // Left of key in the order is a larger value in the table.
                if (at < keyAt) != (to > now) { passed.append(key) }
            }
        }
        return passed
    }

    /// An order write's changes for plan (applyOrder). Under drift correction, which knows where only the drawn
    /// items stand (DriftCorrectionScope), they pass no key it didn't plan (seen).
    static func orderChanges(for plan: OrderPlan, ordered: [ItemKey], in table: PositionTable) throws -> [PositionChange] {
        try orderChanges(
            ordered.filter { table[$0] != nil },
            in: table,
            fixed: plan.fixed.union(OrderWriteOrigin.unwritableKeys(in: table)),
            members: plan.members.filter { table[$0] != nil },
            spreads: !plan.hasUnknownMember,
            moved: plan.moved,
            sequence: plan.sequence,
            seen: DriftCorrectionScope.live == nil ? nil : Set(ordered + plan.members)
        )
    }

    /// The keys outside planned, anywhere in the table, that a changed key passes: the two compare one way before
    /// the write and the other way after it. Pinned keys don't count. Drift correction refuses any, since an item
    /// the bar doesn't draw (another section's, an app's Item-N keys) has a place it can't see.
    static func passesUnplanned(_ changes: [PositionChange], planned: Set<ItemKey>, in table: PositionTable) -> [ItemKey] {
        let after = table.applying(changes)
        let changed = Set(changes.map(\.key))
        let outside = table.keys.filter { !planned.contains($0) && !changed.contains($0) && !$0.isPinned }
        return changes.flatMap { change -> [ItemKey] in
            guard let from = change.from, let to = change.to else { return [] }
            return outside.filter { key in
                guard let before = table[key], let now = after[key] else { return false }
                return (from > before) != (to > now)
            }
        }
    }

    /// The fixed keys that stay as anchors: a longest run of them, in their desired order, whose values already
    /// decrease (left to right) above the floor.
    static func anchorRun(of fixedKeys: [ItemKey], in table: PositionTable, moved: Set<ItemKey> = []) -> Set<ItemKey> {
        let values = fixedKeys.map { table[$0] ?? table.floor }
        let weights = runWeights(fixedKeys, moved: moved)
        return Set((keptIndices(values, fixed: [], above: table.floor, weights: weights) ?? []).map { fixedKeys[$0] })
    }

    /// Whether applying changes gives a key another key's value.
    static func introducesTie(_ changes: [PositionChange], in table: PositionTable) -> Bool {
        let after = table.applying(changes)
        let changed = Set(changes.map(\.key))
        let values = changes.compactMap { after[$0.key] }
        let others = Set(after.keys.filter { !changed.contains($0) }.compactMap { after[$0] })
        return values.contains(where: others.contains) || Set(values).count < values.count
    }

    /// Keeps the keys of a longest decreasing run through every fixed key, and moves each other key next to
    /// the kept or placed key beside it: after its left neighbour, or, at the start, before its right one. Next
    /// to means between that key and the next value of any key in the table (PositionPlanner.move).
    ///
    /// A run of keys between two kept ones goes in after the left one when no item without a known key stands
    /// between that one and the run (unknownBetween), else right to left before the right one when none stands
    /// there, so a key stepped past its known neighbour stays on the near side of an item the plan can't see.
    /// With such an item on both sides, or on the one side a run at the start or end has, the plan is refused
    /// (PassesUnknownItem). The fixed keys must already decrease above the floor (anchorRun); otherwise nothing
    /// is planned.
    static func orderAroundKept(
        _ keys: [ItemKey],
        in table: PositionTable,
        fixed: Set<ItemKey>,
        moved: Set<ItemKey> = [],
        unknownBetween: ((ItemKey, ItemKey) -> Int)? = nil
    ) throws -> [PositionChange] {
        let values = keys.map { table[$0] ?? table.floor }
        let fixedIndices = Set(keys.indices.filter { fixed.contains(keys[$0]) })
        guard let kept = keptIndices(values, fixed: fixedIndices, above: table.floor, weights: runWeights(keys, moved: moved)) else {
            return []
        }
        var working = table
        let unknown = unknownBetween ?? { _, _ in 0 }
        // The keys before the first kept one go in right to left, each before the one after it.
        let firstKept = kept.min() ?? keys.count
        if firstKept > 0, firstKept < keys.count, unknown(keys[firstKept - 1], keys[firstKept]) > 0 {
            throw PassesUnknownItem(keys: Array(keys[..<firstKept]))
        }
        var next = firstKept < keys.count ? keys[firstKept] : nil
        for index in stride(from: firstKept - 1, through: 0, by: -1) {
            if let anchor = next {
                working = try working.applying(PositionPlanner.move(keys[index], .before, anchor, in: working))
            }
            next = keys[index]
        }
        // The rest go in run by run, from a kept key with no unknown item in between.
        var index = firstKept + 1
        while index < keys.count {
            guard !kept.contains(index) else {
                index += 1
                continue
            }
            var end = index
            while end < keys.count, !kept.contains(end) {
                end += 1
            }
            working = try placeRun(index ..< end, of: keys, in: working, unknown: unknown)
            index = end
        }
        return working.changedKeys(comparedTo: table).sorted().map {
            PositionChange(key: $0, from: table[$0], to: working[$0])
        }
    }

    /// Places the keys of run, which follows a kept key, next to a kept key with no item without a known key in
    /// between: after the one on the left, else right to left before the one on the right; refused
    /// (PassesUnknownItem) when neither side is clear.
    static func placeRun(
        _ run: Range<Int>,
        of keys: [ItemKey],
        in table: PositionTable,
        unknown: (ItemKey, ItemKey) -> Int
    ) throws -> PositionTable {
        var working = table
        let left = keys[run.lowerBound - 1]
        if unknown(left, keys[run.lowerBound]) == 0 {
            var previous = left
            for position in run {
                working = try working.applying(PositionPlanner.move(keys[position], .after, previous, in: working))
                previous = keys[position]
            }
        } else if run.upperBound < keys.count, unknown(keys[run.upperBound - 1], keys[run.upperBound]) == 0 {
            var next = keys[run.upperBound]
            for position in run.reversed() {
                working = try working.applying(PositionPlanner.move(keys[position], .before, next, in: working))
                next = keys[position]
            }
        } else {
            throw PassesUnknownItem(keys: Array(keys[run]))
        }
        return working
    }

    /// The indices of a heaviest strictly decreasing run of values above floor that includes every fixed index,
    /// or nil when the fixed ones aren't decreasing between themselves (or one sits at or below floor). Each index
    /// weighs its weights entry (runWeights), or 1 without weights: then the run is a longest one. Of equal runs,
    /// the one ending earliest wins, as before.
    nonisolated static func keptIndices(_ values: [Double], fixed: Set<Int>, above floor: Double, weights: [Int]? = nil) -> Set<Int>? {
        let sortedFixed = fixed.sorted()
        for (a, b) in zip(sortedFixed, sortedFixed.dropFirst()) where !(values[a] > values[b]) {
            return nil
        }
        guard sortedFixed.allSatisfy({ values[$0] > floor }) else { return nil }
        // An index can join the run only if it agrees with every fixed one.
        let compatible = values.indices.filter { index in
            values[index] > floor && sortedFixed.allSatisfy { fixedIndex in
                index == fixedIndex || (index < fixedIndex ? values[index] > values[fixedIndex] : values[index] < values[fixedIndex])
            }
        }
        let weight = { (index: Int) in weights?[index] ?? 1 }
        var score = [Int: Int](), back = [Int: Int]()
        for (position, index) in compatible.enumerated() {
            score[index] = weight(index)
            for earlier in compatible[..<position] where values[earlier] > values[index]
                && (score[earlier] ?? 0) + weight(index) > (score[index] ?? 0) {
                score[index] = (score[earlier] ?? 0) + weight(index)
                back[index] = earlier
            }
        }
        guard var index = compatible.max(by: { (score[$0] ?? 0) < (score[$1] ?? 0) }) else { return [] }
        var run: Set<Int> = [index]
        while let earlier = back[index] {
            run.insert(earlier)
            index = earlier
        }
        // Every fixed index agrees with every compatible one, so adding it keeps the run decreasing.
        return run.union(fixed)
    }
}
