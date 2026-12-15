//
//  ConcealedOrderWriteWorld.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
@testable import Thaw

/// A concealed order write's world without the live table or a live walk: a fake position store that records what
/// each write asked for and, under a swap's landing, changes only the arriving items' keys (N10), a controller over
/// scratch defaults, and a manager whose cache holds the items.
@MainActor
enum ConcealedOrderWriteWorld {
    final class Store: MenuBarPositionStoring {
        var raw: [String: Double]
        private(set) var recordedOrders: [[String]] = []
        private(set) var recordedWalkedScopeActive: [Bool] = []
        private(set) var touchedKeys: [String] = []
        /// The spacer protection each write ran under (SpacerOrderProtection.childForConcealedWrite).
        private(set) var recordedProtections: [SpacerOrderProtection?] = []
        /// Whether each write ran under a landing (SwapWriteScope.active), which allows only the arriving icons' keys.
        private(set) var recordedLandingScopes: [Bool] = []
        /// The keys each write changed.
        private(set) var recordedChanges: [[String]] = []
        /// Whether each write ran under an apply's task-locals: its report, moved items or Apple scope.
        private(set) var recordedApplyScopes: [Bool] = []
        /// Run once, after the next respace: past the write's last stage check, before its commit (#488).
        var afterRespace: (@MainActor () -> Void)?

        init(_ raw: [String: Double]) {
            self.raw = raw
        }

        func key(for item: MenuBarItem) -> String {
            "status:\(item.tag.namespace.bundleIdentifier ?? "unknown")::\(item.tag.title)"
        }

        func currentPositions() -> [String: Int] { raw.mapValues(Int.init) }
        func readPositions() -> [String: Int] { raw.mapValues(Int.init) }
        func readRawPositions() -> [String: Double] { raw }
        func positionsDomainIsAccessible() -> Bool { true }
        func parseStatusKey(_: String) -> PositionStatusKey? { nil }
        func isParkedWeight(_: Int) -> Bool { false }
        func isProvenAbsent(_: String) -> Bool { false }
        func resetAbsenceEvidence() {}
        func recordAbsenceEvidence(seen _: Set<String>, blank _: Set<String>) -> Set<String> { [] }

        func resolveKey(
            for item: MenuBarItem,
            existingKeys: [String],
            positions _: [String: Int],
            liveItems _: [MenuBarItem]
        ) -> String? {
            let candidate = key(for: item)
            return existingKeys.contains(candidate) ? candidate : nil
        }

        func move(item _: MenuBarItem, to _: MoveDestination, liveItems _: [MenuBarItem], experimentalSystemItemHiding _: Bool) -> Bool {
            false
        }

        func applyOrder(desiredOrder _: [String], liveItems _: [MenuBarItem], experimentalSystemItemHiding _: Bool) -> [String] {
            []
        }

        func respaceOrder(
            desiredOrder: [String],
            liveItems: [MenuBarItem],
            experimentalSystemItemHiding _: Bool
        ) -> [String] {
            recordedOrders.append(desiredOrder)
            recordedWalkedScopeActive.append(WalkedScope.listed != nil)
            recordedProtections.append(SpacerOrderProtection.current)
            recordedLandingScopes.append(SwapWriteScope.active)
            recordedApplyScopes.append(LayoutApplyReport.current != nil || !EditScope.moved.isEmpty || ProfileOrderScope.apple != nil)
            let byID = Dictionary(liveItems.map { ($0.uniqueIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
            let items = desiredOrder.compactMap { byID[$0] }
            let values = SwapWriteScope.active ? landingValues(items) : respacedValues(items)
            var changed: [String] = []
            var placed: [String] = []
            for item in items {
                let statusKey = key(for: item)
                guard let newWeight = values[statusKey], raw[statusKey] != newWeight else { continue }
                raw[statusKey] = newWeight
                changed.append(statusKey)
                touchedKeys.append(statusKey)
                placed.append(item.canonicalIdentifier)
            }
            // As the real writer tells a landing which of its arriving icons it wrote (OrderTableWriter.didWrite).
            SwapLandingReport.noteWritten(placed.filter(SwapWriteScope.arriving.contains))
            recordedChanges.append(changed)
            if let hook = afterRespace {
                afterRespace = nil
                MainActor.assumeIsolated { hook() }
            }
            return changed
        }

        /// Outside a landing: every item at 300 - index * 10.
        private func respacedValues(_ items: [MenuBarItem]) -> [String: Double] {
            Dictionary(items.enumerated().map { (key(for: $1), Double(300 - $0 * 10)) }, uniquingKeysWith: { first, _ in first })
        }

        /// Under a landing only the arriving items' keys may change (SwapWriteScope; the real writer plans every other key
        /// as fixed, MechanismPositionStore.orderChanges): the others keep their values, the longest run of them already
        /// in order is the anchors, and each arriving item goes midway between the anchor or arriving item placed on its
        /// left and the next lower value in the table (20 below with none), or, with nothing on its left, midway between
        /// the first anchor and the next higher value (20 above).
        private func landingValues(_ items: [MenuBarItem]) -> [String: Double] {
            let keys = items.map(key(for:))
            let arriving = Set(items.filter { SwapWriteScope.arriving.contains($0.canonicalIdentifier) }.map(key(for:)))
            let fixed = keys.filter { !arriving.contains($0) && raw[$0] != nil }
            let anchors = Set(Self.longestDecreasingRun(fixed.compactMap { raw[$0] }).map { fixed[$0] })
            var table = raw
            var values: [String: Double] = [:]
            var left: Double?
            for itemKey in keys {
                if anchors.contains(itemKey) {
                    left = table[itemKey]
                    continue
                }
                guard arriving.contains(itemKey) else { continue }
                let others = table.filter { $0.key != itemKey }.map(\.value)
                let value: Double
                if let left {
                    value = (left + (others.filter { $0 < left }.max() ?? left - 20)) / 2
                } else if let right = keys.first(where: anchors.contains).flatMap({ table[$0] }) {
                    value = (right + (others.filter { $0 > right }.min() ?? right + 20)) / 2
                } else {
                    continue
                }
                table[itemKey] = value
                values[itemKey] = value
                left = value
            }
            return values
        }

        /// The indices of a longest strictly decreasing run through values, the one ending first on a tie.
        static func longestDecreasingRun(_ values: [Double]) -> [Int] {
            guard !values.isEmpty else { return [] }
            var length = Array(repeating: 1, count: values.count)
            var previous = Array(repeating: -1, count: values.count)
            for index in values.indices {
                for earlier in 0 ..< index where values[earlier] > values[index] && length[earlier] + 1 > length[index] {
                    length[index] = length[earlier] + 1
                    previous[index] = earlier
                }
            }
            var index = length.firstIndex(of: length.max() ?? 1) ?? 0
            var run: [Int] = []
            while index >= 0 {
                run.append(index)
                index = previous[index]
            }
            return run.reversed()
        }

        func breakTiedSiblingWeights(liveItems _: [MenuBarItem]) -> [String] { [] }
        func applyControlItemOrder(desiredOrder _: [MenuBarItem], opaqueVisibleKeys _: [String], liveItems _: [MenuBarItem]) -> [String] { [] }

        func patchPositions(_ values: [String: Double], hold _: PositionWriteHold) throws -> [String] {
            for (k, v) in values { raw[k] = v }
            return Array(values.keys)
        }

        func removePositions(_ keys: Set<String>, hold _: PositionWriteHold) throws -> [String] {
            for k in keys { raw.removeValue(forKey: k) }
            return Array(keys)
        }
    }

    static func item(_ name: String, pid: pid_t = 200, x: CGFloat = 900) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.\(name.lowercased())"), title: name, windowID: CGWindowID(pid), instanceIndex: 0),
            windowID: CGWindowID(pid),
            ownerPID: pid,
            sourcePID: pid,
            bounds: CGRect(x: x, y: 2, width: 26, height: 24),
            title: name,
            isOnScreen: true
        )
    }

    final class StubSectionHider: SectionHiding {
        var unavailableReason: String?
        var isPerApp: Bool { false }
        var perAppHidden: Set<String> { [] }
        var perAppUntracked: Set<String> { [] }
        var perAppChangedExternally: Set<String> { [] }
        func apply(_ plan: HidingPlan, presenting _: Set<String>) async -> HidingApplyOutcome { .applied(plan) }
        func userWantsHidden(_: Set<String>) {}
    }

    /// A controller over the scratch Defaults.store (callers' suites carry `.scratchDefaults`), with `items` in Hidden in
    /// that order and `visible` in Visible. Its setup edits aren't explicit, so no spacer is corrected.
    static func controller(hidden items: [MenuBarItem], visible: [MenuBarItem] = []) -> RebrabSectionController {
        let controller = RebrabSectionController(
            context: nil,
            hider: StubSectionHider(),
            defaults: Defaults.store,
            ownBundleIDs: []
        )
        for item in items { controller.setSection(.hidden, item: item) }
        for item in visible { controller.setSection(.visible, item: item) }
        controller.setSectionOrder(items.map(\.uniqueIdentifier), for: .hidden)
        return controller
    }

    static func make(hidden items: [MenuBarItem], visible: [MenuBarItem] = []) -> (
        manager: MenuBarItemManager,
        controller: RebrabSectionController,
        store: Store,
        permitted: PermittedPositionStore
    ) {
        let controller = ConcealedOrderWriteWorld.controller(hidden: items, visible: visible)
        let all = items + visible
        let manager = MenuBarItemManager()
        manager.positionsDomainAccessCache = (true, .now)
        manager.itemCache[.hidden] = items
        manager.itemCache[.visible] = visible
        var weights: [String: Double] = [:]
        for (idx, item) in all.enumerated() {
            weights["status:\(item.tag.namespace.bundleIdentifier ?? "")::\(item.tag.title)"] = Double(100 + idx * 10)
        }
        let store = Store(weights)
        let permitted = PermittedPositionStore(wrapping: store)
        return (manager, controller, store, permitted)
    }
}
