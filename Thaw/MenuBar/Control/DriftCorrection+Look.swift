//
//  DriftCorrection+Look.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import os.lock

/// What drift correction reads off the bar, which items it takes for moved, and where it puts them back.
extension DriftCorrection {
    /// One walk's view of the bar, by canonical identifier: every item it draws left to right (Apple's and the
    /// record's unknown ones included), the recorded Visible members among them, and each one's table value.
    nonisolated struct Look: Equatable, Sendable {
        var sequence: [String]
        var members: [String]
        var values: [String: Double]
    }

    /// The items one bar draws, left to right: not control items (Rebrab places its own icon), not items parked off
    /// the bar, and only frames on screen. `drawnItems` already has macOS's overflow and concealed items taken out
    /// (DriftCorrector's readDrawn). Nil when the frames span several bars, which don't share an x axis.
    @MainActor
    static func barItems(_ drawnItems: [MenuBarItem], displays: [CGRect] = BarAxis.liveDisplayBounds()) -> [MenuBarItem]? {
        guard !ControlOrderRules.framesSpanSeveralBars(drawnItems, displays: displays) else { return nil }
        return MenuBarItem.sortByLeadingEdge(drawnItems.filter { item in
            !item.isControlItem && item.isOnScreen && item.bounds.width > 0 && !item.isParkedOffMenuBarBand(among: drawnItems, screens: displays)
        })
    }

    /// The bar as a Look. Members are the recorded items that aren't Apple's; values are by canonical identifier.
    @MainActor
    static func look(
        of drawnItems: [MenuBarItem],
        recorded: [String],
        values: [String: Double] = [:],
        displays: [CGRect] = BarAxis.liveDisplayBounds()
    ) -> Look? {
        guard let onBar = barItems(drawnItems, displays: displays),
              Set(onBar.map(\.canonicalIdentifier)).count == onBar.count // Two items one identifier can't be told apart.
        else { return nil }
        let siblings = untitledSiblings(onBar)
        for (bundleID, identifiers) in siblings where untitledRefusals.withLock({ $0.insert(bundleID).inserted }) {
            driftLog.info("Drift: not judging the order of \(identifiers.count) untitled item(s) of an app")
        }
        let refused = Set(siblings.values.joined())
        let items = onBar.filter { !refused.contains($0.canonicalIdentifier) }
        let recordedKeys = Set(recorded.map(SectionLayoutRecord.key))
        let members = items.filter { !OrderWriteOrigin.isAppleOwned($0) && recordedKeys.contains($0.canonicalIdentifier) }
        return Look(sequence: items.map(\.canonicalIdentifier), members: members.map(\.canonicalIdentifier), values: values)
    }

    /// #309: the untitled items (`Item-K`) of each app, not Apple's, that draws two or more, by bundle ID. The walk names them
    /// by their order among the app's untitled children, so their names can swap with nothing moved (an item gained or lost a
    /// title, or the app changed its items: UntitledKeyDrift). Their order isn't judged, so drift correction never moves them
    /// to match names; real drift of them isn't corrected either.
    nonisolated static func untitledSiblings(_ items: [MenuBarItem]) -> [String: [String]] {
        let untitled = items.filter { !OrderWriteOrigin.isAppleOwned($0) && MenuBarItemTag.isGenericItemTitle($0.tag.title) }
        return Dictionary(grouping: untitled) { $0.tag.namespace.bundleIdentifier ?? "" }
            .filter { !$0.key.isEmpty && $0.value.count >= 2 }
            .mapValues { $0.map(\.canonicalIdentifier) }
    }

    /// The apps whose untitled order has been refused since launch, so each is logged once.
    private static let untitledRefusals = OSAllocatedUnfairLock(initialState: Set<String>())
    private static let driftLog = DiagLog(category: "DriftCorrection")

    /// The drawn order, left to right, of the recorded Visible members (Look.members).
    @MainActor
    static func drawnOrder(of drawnItems: [MenuBarItem], recorded: [String], displays: [CGRect] = BarAxis.liveDisplayBounds()) -> [String]? {
        look(of: drawnItems, recorded: recorded, displays: displays)?.members
    }

    /// The items that moved between the agreeing look and now: among the items both draw, every one outside a
    /// longest run still in the agreeing look's order. Of the runs that long, the one keeping the most items whose
    /// table value hasn't changed wins, so the item that was moved is taken for moved, not a neighbour that stayed.
    /// Nil when nothing moved.
    nonisolated static func moved(from base: Look, to now: Look) -> Set<String>? {
        var rank: [String: Int] = [:]
        for (index, identifier) in base.sequence.enumerated() where rank[identifier] == nil {
            rank[identifier] = index
        }
        var seen = Set<String>()
        let common = now.sequence.filter { rank[$0] != nil && seen.insert($0).inserted }
        guard common.count > 1 else { return nil }
        // Length first (each item weighs more than every tie-break together), then unchanged values.
        let weights = common.map { identifier in
            common.count + 1 + (base.values[identifier] != nil && base.values[identifier] == now.values[identifier] ? 1 : 0)
        }
        let kept = heaviestRun(common.compactMap { rank[$0] }, weights: weights)
        let moved = Set(common.indices.filter { !kept.contains($0) }.map { common[$0] })
        return moved.isEmpty ? nil : moved
    }

    /// Positive evidence that these items moved: each has a table value now and at the agreeing look, and they differ.
    /// An item with no value, or the value it had, may be one a longest run left out though it never moved.
    nonisolated static func everyValueChanged(_ items: Set<String>, from base: Look, to now: Look) -> Bool {
        items.allSatisfy { identifier in
            guard let value = now.values[identifier], let before = base.values[identifier] else { return false }
            return value != before
        }
    }

    /// The positions of a heaviest strictly increasing run of values.
    nonisolated static func heaviestRun(_ values: [Int], weights: [Int]) -> Set<Int> {
        var best = weights
        var previous = Array(repeating: -1, count: values.count)
        for index in values.indices {
            for earlier in 0 ..< index where values[earlier] < values[index] && best[earlier] + weights[index] > best[index] {
                best[index] = best[earlier] + weights[index]
                previous[index] = earlier
            }
        }
        guard var cursor = best.indices.max(by: { best[$0] < best[$1] }) else { return [] }
        var run = Set<Int>()
        while cursor >= 0 {
            run.insert(cursor)
            cursor = previous[cursor]
        }
        return run
    }

    /// The neighbour a moved item is put back beside: the item before it at the agreeing look (it goes right after),
    /// or, when none is drawn, the one after it (it goes right before).
    nonisolated struct Anchor: Equatable, Sendable {
        var identifier: String
        var isBefore: Bool
    }

    /// What a correction writes: the Visible order, and each moved item's anchor.
    struct Correction: Equatable {
        var order: [String]
        var anchors: [String: Anchor]
    }

    /// The Visible order a correction writes: every item the bar draws, left to right, with each moved item taken out
    /// and put back right after the item before it at the agreeing look, or before the one after it, whichever is
    /// still drawn. Items the agreeing look didn't have keep their places and are never a neighbour to put one back
    /// beside. Nil when a moved item has no neighbour from the agreeing look left on the bar.
    @MainActor
    static func correctedOrder(
        of drawnItems: [MenuBarItem],
        base: Look,
        moved: Set<String>,
        displays: [CGRect] = BarAxis.liveDisplayBounds()
    ) -> Correction? {
        guard let drawn = barItems(drawnItems, displays: displays) else { return nil }
        var result = drawn.filter { !moved.contains($0.canonicalIdentifier) }
        var anchors: [String: Anchor] = [:]
        let sequence = base.sequence
        for (index, identifier) in sequence.enumerated() where moved.contains(identifier) {
            guard let item = drawn.first(where: { $0.canonicalIdentifier == identifier }) else { return nil }
            let placed = result.map(\.canonicalIdentifier)
            if let before = sequence[..<index].last(where: placed.contains), let at = placed.firstIndex(of: before) {
                result.insert(item, at: at + 1)
                anchors[identifier] = Anchor(identifier: before, isBefore: true)
            } else if let after = sequence[(index + 1)...].first(where: placed.contains), let at = placed.firstIndex(of: after) {
                result.insert(item, at: at)
                anchors[identifier] = Anchor(identifier: after, isBefore: false)
            } else {
                return nil
            }
        }
        return Correction(order: result.map(\.uniqueIdentifier), anchors: anchors)
    }
}
