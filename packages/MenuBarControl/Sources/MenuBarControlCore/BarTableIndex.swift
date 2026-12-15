//
//  BarTableIndex.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation

/// Pre-indexed snapshot and position table shared across resolution, unnamed-item pairing, and overflow listing.
///
/// Computing `locationCandidates`, `overflowCut`, `visibleRightToLeft`, `predictedValues`, and per-location table
/// buckets once eliminates repeated full-table sorts and path normalizations inside inner loops.
struct BarTableIndex: Sendable {
    struct IndexedItem: Sendable {
        let item: DrawnItem
        let locations: [String]
    }

    typealias Entry = (key: ItemKey, value: Double)

    let snapshot: MenuBarSnapshot
    let table: PositionTable

    let overflowCut: CGFloat?
    let tableItems: [IndexedItem]
    let others: [DrawnItem]
    let visibleRightToLeft: [IndexedItem]
    let overflow: [IndexedItem]
    let predictedValues: [Int: Double]
    let overflowStart: Double

    /// Module entries sorted ascending (same order as `table.leftToRight.reversed().filter(\.key.isModule)`).
    let moduleEntriesAscending: [Entry]
    /// Numeric status entries per location, sorted descending (same order as `table.leftToRight.filter { ... }`).
    let descendingByLocation: [String: [Entry]]
    /// Count of `Item-N` keys per location across all keys in `table.raw` (numeric or not).
    let positionalCountByLocation: [String: Int]
    /// All status keys per location across all keys in `table.raw` (numeric or not).
    let allStatusKeysByLocation: [String: [ItemKey]]
    /// Status items in `snapshot` matching each location candidate, in `snapshot.items` order.
    let drawnStatusByLocation: [String: [IndexedItem]]
    /// Visible status items sorted left to right (`minX`, tie-broken by `childIndex`).
    let visibleStatusLeftToRight: [IndexedItem]

    init(snapshot: MenuBarSnapshot, table: PositionTable) {
        self.snapshot = snapshot
        self.table = table

        let cut = snapshot.items.first { $0.kind == .overflowIndicator }?.frame.maxX
        overflowCut = cut

        var parsedTableItems: [IndexedItem] = []
        parsedTableItems.reserveCapacity(snapshot.items.count)
        var parsedOthers: [DrawnItem] = []
        var parsedVisible: [IndexedItem] = []
        var parsedOverflow: [IndexedItem] = []
        var parsedVisibleStatus: [IndexedItem] = []
        var drawnByLoc: [String: [IndexedItem]] = [:]

        for item in snapshot.items {
            guard item.isTableItem else {
                parsedOthers.append(item)
                continue
            }
            let locations = item.kind == .statusItem ? item.locationCandidates : []
            let indexed = IndexedItem(item: item, locations: locations)
            parsedTableItems.append(indexed)
            if item.kind == .statusItem {
                for loc in locations {
                    drawnByLoc[loc, default: []].append(indexed)
                }
            }
            if let cut, item.frame.minX < cut - 0.5 {
                parsedOverflow.append(indexed)
            } else {
                parsedVisible.append(indexed)
                if item.kind == .statusItem {
                    parsedVisibleStatus.append(indexed)
                }
            }
        }

        parsedVisible.sort {
            $0.item.frame.maxX != $1.item.frame.maxX
                ? $0.item.frame.maxX > $1.item.frame.maxX
                : $0.item.childIndex < $1.item.childIndex
        }
        parsedVisibleStatus.sort {
            $0.item.frame.minX != $1.item.frame.minX
                ? $0.item.frame.minX < $1.item.frame.minX
                : $0.item.childIndex < $1.item.childIndex
        }

        var predicted: [Int: Double] = [:]
        predicted.reserveCapacity(parsedVisible.count)
        var position = 0.0
        for entry in parsedVisible {
            predicted[entry.item.childIndex] = position
            position += entry.item.frame.width
        }

        tableItems = parsedTableItems
        others = parsedOthers
        visibleRightToLeft = parsedVisible
        overflow = parsedOverflow
        predictedValues = predicted
        overflowStart = position
        drawnStatusByLocation = drawnByLoc
        visibleStatusLeftToRight = parsedVisibleStatus

        var modules: [Entry] = []
        var byLocDescending: [String: [Entry]] = [:]
        var positionalCounts: [String: Int] = [:]
        var allStatusKeys: [String: [ItemKey]] = [:]

        for (rawKey, plistValue) in table.raw {
            let key = ItemKey(rawKey)
            switch key {
            case .status(let location, _):
                allStatusKeys[location, default: []].append(key)
                if key.isPositionallyNamed {
                    positionalCounts[location, default: 0] += 1
                }
                if table.hasUsablePositions, let number = plistValue.number {
                    byLocDescending[location, default: []].append((key, number))
                }
            case .module:
                if table.hasUsablePositions, let number = plistValue.number {
                    modules.append((key, number))
                }
            case .other:
                break
            }
        }

        modules.sort { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }
        for location in byLocDescending.keys {
            if let count = byLocDescending[location]?.count, count > 1 {
                byLocDescending[location]?.sort { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            }
        }

        moduleEntriesAscending = modules
        descendingByLocation = byLocDescending
        positionalCountByLocation = positionalCounts
        allStatusKeysByLocation = allStatusKeys
    }

    func isInOverflow(_ item: DrawnItem) -> Bool {
        guard item.isTableItem, let overflowCut else { return false }
        return item.frame.minX < overflowCut - 0.5
    }

    /// Table entries matching `item`, sorted ascending (same order as `table.leftToRight.reversed().filter { matches(...) }`).
    func matchingEntriesAscending(for item: IndexedItem) -> [Entry] {
        if item.item.kind == .systemItem {
            return moduleEntriesAscending
        }
        let locations = item.locations
        if locations.isEmpty { return [] }
        if locations.count == 1 {
            guard let desc = descendingByLocation[locations[0]] else { return [] }
            return desc.count <= 1 ? desc : Array(desc.reversed())
        }
        var firstMatch: [Entry]?
        var combined: [Entry] = []
        var hasMultiple = false
        for location in locations {
            guard let bucket = descendingByLocation[location], !bucket.isEmpty else { continue }
            if hasMultiple {
                combined.append(contentsOf: bucket)
            } else if let existing = firstMatch {
                combined.reserveCapacity(existing.count + bucket.count)
                combined.append(contentsOf: existing)
                combined.append(contentsOf: bucket)
                hasMultiple = true
            } else {
                firstMatch = bucket
            }
        }
        if hasMultiple {
            combined.sort { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }
            return combined
        }
        guard let single = firstMatch else { return [] }
        return single.count <= 1 ? single : Array(single.reversed())
    }
}
