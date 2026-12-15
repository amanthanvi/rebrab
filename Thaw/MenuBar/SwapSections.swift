//
//  SwapSections.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// What a swap back commits (rounds 4 and 5 on #62), decided on the layout as it is now: each item still where the swap
/// put it goes back to its section from before the swap. An item the user moved or assigned while swapped, or one that
/// appeared then, keeps its section. In each section the items keep their order now, and each item coming back goes next
/// to its nearest neighbour from before the swap.
nonisolated enum SwapSections {
    struct TradeBack: Equatable, Sendable {
        var sectionMap: [String: String]
        var order: [String: [String]]
    }

    /// - Parameter kept: more items that stay where they are, by canonical identifier (an unread grab's: reordered).
    static func tradeBack(
        _ memory: SwapMemory,
        sectionMap current: [String: String],
        order: [String: [String]],
        keeping kept: Set<String> = [],
        canHide: (String) -> Bool = { _ in true }
    ) -> TradeBack {
        var map = current
        var arriving: [String: Set<String>] = [:]
        for (item, section) in current where !isProtected(item, in: memory) && !kept.contains(MenuBarItemTag.canonicalPersistentIdentifier(item)) {
            guard let was = memory.sectionsBefore[item], memory.sectionsSwapped[item] == section, was != section else { continue }
            guard was == MenuBarSectionName.visible.rawValue || canHide(item) else { continue }
            map[item] = was
            arriving[was, default: []].insert(item)
        }
        var result: [String: [String]] = [:]
        for section in Set(order.keys).union(arriving.keys) {
            let staying = (order[section] ?? []).filter { map[$0] == section }
            result[section] = merged(staying, inserting: arriving[section] ?? [], reference: memory.orderBefore[section] ?? [])
        }
        return TradeBack(sectionMap: map, order: result)
    }

    /// Whether the user moved or assigned item while swapped, or an unnamed item of its app: it stays where it is.
    static func isProtected(_ item: String, in memory: SwapMemory) -> Bool {
        memory.movedByUser.contains(MenuBarItemTag.canonicalPersistentIdentifier(item)) || memory.unnamedApps[app(of: item)] != nil
    }

    /// The app part of an item's identifier: what comes before its first colon.
    static func app(of item: String) -> String {
        item.split(separator: ":", maxSplits: 1).first.map(String.init) ?? item
    }

    /// The items the swap moves into Visible: from Hidden before it.
    static func arriving(_ memory: SwapMemory) -> Set<String> {
        let visible = MenuBarSectionName.visible.rawValue
        return Set(memory.sectionsSwapped.filter { $0.value == visible && memory.sectionsBefore[$0.key] != visible }.keys)
    }

    /// The departing items the swap back is confirmed by, each with where it was drawn before the swap: drawn then, and
    /// back in Visible after the trade.
    static func expectedBack(_ memory: SwapMemory, sectionMap: [String: String]) -> [String: SwapPlace] {
        let visible = MenuBarSectionName.visible.rawValue
        return memory.placesBefore.filter { sectionMap[$0.key] == visible }
    }

    /// The items of among whose drawn order against their neighbours changed from before to now: drawn left of the
    /// item's left neighbour from before, or right of its right one. Items drawn in only one of the reads don't count,
    /// nor do neighbours that aren't drawn now.
    static func reordered(before: [String], now: [String], among items: Set<String>) -> Set<String> {
        let position = Dictionary(now.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let drawnBoth = before.filter { position[$0] != nil }
        var changed = Set<String>()
        for (index, item) in drawnBoth.enumerated() where items.contains(item) {
            guard let at = position[item] else { continue }
            let left = index > drawnBoth.startIndex ? position[drawnBoth[index - 1]] : nil
            let right = index + 1 < drawnBoth.endIndex ? position[drawnBoth[index + 1]] : nil
            if left.map({ at < $0 }) == true || right.map({ at > $0 }) == true { changed.insert(item) }
        }
        return changed
    }

    /// The sections a swap reads: membership from the section record (section, which is the controller's answer: the
    /// item's assignment, else Hidden if its app is hidden, else Visible, as main reads an unassigned item), and each
    /// section's order from the record. The cache-built snapshot only adds the items the record doesn't list, next to
    /// their neighbours in it: a cache read right after launch can show a concealed item as Visible, and a swap that
    /// trusted it would empty Hidden. An item the snapshot names in another form of an identifier the record lists
    /// (MenuBarItemTag.canonicalPersistentIdentifier) is the record's item, not another one.
    static func fromRecord(
        _ record: [String: [String]],
        snapshot: [String: [String]],
        section: (String) -> String
    ) -> (sectionMap: [String: String], order: [String: [String]]) {
        let named = [MenuBarSectionName.visible, .hidden, .alwaysHidden].map(\.rawValue)
        let reference = named.flatMap { snapshot[$0] ?? [] } + snapshot.filter { !named.contains($0.key) }.sorted { $0.key < $1.key }.flatMap(\.value)
        var map: [String: String] = [:]
        var seen = Set<String>()
        for item in record.values.joined() + reference where seen.insert(MenuBarItemTag.canonicalPersistentIdentifier(item)).inserted {
            map[item] = section(item)
        }
        var order: [String: [String]] = [:]
        for (listed, items) in record {
            order[listed, default: []] += items.filter { map[$0] == listed }
        }
        let placed = Set(order.values.joined())
        var rest: [String: Set<String>] = [:]
        for (item, member) in map where !placed.contains(item) {
            rest[member, default: []].insert(item)
        }
        for (member, items) in rest {
            order[member] = merged(order[member] ?? [], inserting: items, reference: reference)
        }
        return (map, order)
    }

    /// current with each of items inserted next to its nearest neighbour in reference that is already placed: after
    /// the one left of it, else before the one right of it, else at the right end. Items are placed in reference's order.
    static func merged(_ current: [String], inserting items: Set<String>, reference: [String]) -> [String] {
        var result = current.filter { !items.contains($0) }
        let ordered = reference.filter(items.contains) + items.subtracting(reference).sorted()
        for item in ordered {
            let index = reference.firstIndex(of: item) ?? reference.endIndex
            if let left = reference[..<index].last(where: result.contains), let at = result.firstIndex(of: left) {
                result.insert(item, at: at + 1)
            } else if index < reference.endIndex, let right = reference[(index + 1)...].first(where: result.contains),
                      let at = result.firstIndex(of: right)
            {
                result.insert(item, at: at)
            } else {
                result.append(item)
            }
        }
        return result
    }
}
