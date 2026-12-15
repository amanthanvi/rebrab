//
//  DriftCorrectionScope+Plan.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControlCore
import MenuBarModel

/// The write checks that it carries out the plan prepare approved: between the two, an item can arrive, a sibling
/// can take a moved item's key, or the user can start something. Any of those writes nothing.
extension DriftCorrectionScope {
    /// One moved item as prepare approved it: its key, its owner's process, the neighbour it goes back beside, and its
    /// key's value at the agreeing look.
    nonisolated struct PlannedMove: Equatable, Sendable {
        var key: String
        var owner: pid_t
        var anchor: DriftCorrection.Anchor
        var agreedValue: Double
    }

    /// A moved key with no value in the table, or the value it had when the bar agreed: no sign it moved (S1).
    nonisolated static func lacksEvidence(_ scope: Scope, in table: PositionTable) -> Bool {
        scope.plan.values.contains { move in
            guard let value = table[ItemKey(move.key)] else { return true }
            return value == move.agreedValue
        }
    }

    /// Why the order about to be written doesn't carry out the plan, or nil when it does. `desired` is the write's
    /// order of live items, left to right; `keyOf` resolves an item's key among the write's own peers.
    @MainActor
    static func refusal(of scope: Scope, desired: [MenuBarItem], keyOf: (MenuBarItem) -> String?) -> String? {
        if let mayWriteNow = scope.mayWriteNow, !mayWriteNow() { return "the pass was interrupted or a gate closed" }
        // Rebrab's own icons are placed by their own rule and are never anyone's neighbour here.
        let order = desired.filter { !$0.isControlItem }
        for (identifier, move) in scope.plan {
            guard let index = order.firstIndex(where: { $0.canonicalIdentifier == identifier }) else {
                return "a moved item isn't in the order"
            }
            let item = order[index]
            guard keyOf(item) == move.key, (item.sourcePID ?? item.ownerPID) == move.owner else {
                return "a moved item's key or owner changed since the pass was prepared"
            }
            let neighbour = move.anchor.isBefore ? order[safe: index - 1] : order[safe: index + 1]
            guard neighbour?.canonicalIdentifier == move.anchor.identifier else {
                return "a moved item's neighbour changed since the pass was prepared"
            }
            let sides = [order[safe: index - 1], order[safe: index + 1]].compactMap { $0?.canonicalIdentifier }
            guard sides.allSatisfy(scope.agreeing.contains) else {
                return "a moved item would sit next to an item the agreeing bar didn't have"
            }
        }
        return nil
    }
}

extension MechanismPositionStore {
    /// Under drift correction, whether this write carries out what its pass prepared, with keys resolved among the
    /// write's own peers (DriftCorrectionScope.refusal). Logged when it doesn't. Not under drift correction: true.
    func driftPlanHolds(_ items: [MenuBarItem], in table: PositionTable, peers: [MenuBarItem]) -> Bool {
        guard let scope = DriftCorrectionScope.live else { return true }
        let reason = DriftCorrectionScope.lacksEvidence(scope, in: table)
            ? "a moved key has no value, or the value it had when the bar agreed"
            : DriftCorrectionScope.refusal(of: scope, desired: items, keyOf: { resolve($0, in: table, peers: peers, forWriting: false)?.rawValue })
        guard let reason else { return true }
        diagLog.info("Drift correction not written: \(reason)")
        return false
    }

    /// The plan's changes, checked under drift correction on the result they'd give (S2): the write's table with the
    /// changes applied, and every peer the bar draws ordered by those values. Each moved item must end next to its
    /// planned anchor on the planned side, with both neighbours from the agreeing look, and still show a sign of
    /// having moved (S1). Anything else, an item that first appeared in the write's own walk included, writes nothing.
    func driftCheckedChanges(for plan: OrderPlan, ordered: [ItemKey], in table: PositionTable, peers: [MenuBarItem]) throws -> [PositionChange] {
        let changes = try Self.orderChanges(for: plan, ordered: ordered, in: table)
        guard let scope = DriftCorrectionScope.live, !scope.plan.isEmpty else { return changes }
        if let reason = driftProjectionRefusal(changes, scope: scope, in: table, peers: peers) {
            diagLog.info("Drift correction not written: \(reason)")
            throw DriftPlanRefused(reason: reason)
        }
        return changes
    }

    /// Why the changes don't carry out the drift pass's plan on the result they'd give, or nil when they do: a change
    /// to a key outside the scope, Rebrab's own dividers included (R3); a drawn peer that can't be placed standing where
    /// a moved item would land (R2); the projected neighbours (S2); and the evidence on this table (S1).
    func driftProjectionRefusal(_ changes: [PositionChange], scope: DriftCorrectionScope.Scope, in table: PositionTable, peers: [MenuBarItem]) -> String? {
        if let outside = DriftCorrectionScope.changesOutsideScope(changes, scope: scope) { return outside }
        let projected = table.applying(changes)
        let places = barPlaces(among: peers, in: table, peers: peers)
        let onBar = MenuBarItem.sortByLeadingEdge(peers.filter { !$0.isControlItem && places[$0.uniqueIdentifier] == .bar })
        var drawn: [(identifier: String, value: Double)] = []
        var unplaced: Set<String> = []
        for item in onBar {
            if let key = resolve(item, in: table, peers: peers, forWriting: false), let value = projected[key] {
                drawn.append((item.canonicalIdentifier, value))
            } else {
                unplaced.insert(item.canonicalIdentifier)
            }
        }
        if let refusal = DriftCorrectionScope.unplacedBesideAnchor(scope, bar: onBar.map(\.canonicalIdentifier), unplaced: unplaced) {
            return refusal
        }
        let order = drawn.sorted { $0.value > $1.value }.map(\.identifier)
        if let refusal = DriftCorrectionScope.projectionRefusal(of: scope, order: order) { return refusal }
        return DriftCorrectionScope.lacksEvidence(scope, in: table) ? "no sign a moved key moved" : nil
    }
}

extension MenuBarItemManager {
    /// Whether a section apply restores the control items' structural order first: Visible's, except under drift
    /// correction, whose prepared order goes only through the guarded write, so it never writes a divider (S3).
    nonisolated static func restoresStructuralControlOrder(section: MenuBarSection.Name, reason: LayoutChangeReason) -> Bool {
        section == .visible && reason != .driftCorrection
    }
}

/// A drift correction whose projected result doesn't carry out its plan (driftCheckedChanges).
struct DriftPlanRefused: Error {
    var reason: String
}

extension DriftCorrectionScope {
    /// A change to a key the scope doesn't name, Rebrab's own divider keys included: drift correction writes its
    /// moved keys and nothing else, so a fallback respace mustn't move a divider (R3).
    nonisolated static func changesOutsideScope(_ changes: [PositionChange], scope: Scope) -> String? {
        changes.contains { !scope.keys.contains($0.key.rawValue) } ? "a change would write a key outside the drifted items'" : nil
    }

    /// A drawn item that can't be placed in the result (no key or no value) standing right next to a moved item's anchor,
    /// on the side the moved item lands, in the bar as drawn now (R2): the moved item could end on either side of it.
    /// One elsewhere can't come between a moved item and the keyed neighbours the projection checks, and refusing for
    /// it would stop drift correction on any bar showing an app with unnamed items (seen live).
    nonisolated static func unplacedBesideAnchor(_ scope: Scope, bar: [String], unplaced: Set<String>) -> String? {
        guard !unplaced.isEmpty else { return nil }
        for (identifier, move) in scope.plan {
            let others = bar.filter { $0 != identifier }
            guard let index = others.firstIndex(of: move.anchor.identifier) else { return "a moved item's anchor isn't drawn" }
            let landing = move.anchor.isBefore ? others[safe: index + 1] : others[safe: index - 1]
            if let landing, unplaced.contains(landing) {
                return "an item that can't be placed stands where a moved item would land"
            }
        }
        return nil
    }

    /// Why the projected left-to-right order of the drawn peers, by canonical identifier, doesn't carry out the plan:
    /// a moved item missing, its anchor not next to it on the planned side (the planner dropped or moved it), or a
    /// neighbour the agreeing look didn't have. Nil when it does.
    nonisolated static func projectionRefusal(of scope: Scope, order: [String]) -> String? {
        for (identifier, move) in scope.plan {
            guard let index = order.firstIndex(of: identifier) else { return "a moved item isn't drawn in the result" }
            let neighbour = move.anchor.isBefore ? order[safe: index - 1] : order[safe: index + 1]
            guard neighbour == move.anchor.identifier else { return "a moved item wouldn't end beside its planned neighbour" }
            let sides = [order[safe: index - 1], order[safe: index + 1]].compactMap { $0 }
            guard sides.allSatisfy(scope.agreeing.contains) else {
                return "a moved item would end next to an item the agreeing bar didn't have"
            }
        }
        return nil
    }
}

private extension Array {
    nonisolated subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
