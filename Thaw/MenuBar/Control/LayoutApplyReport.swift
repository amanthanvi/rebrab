//
//  LayoutApplyReport.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControlCore
import MenuBarModel

/// What one layout apply (a restore, Rebuild) did, as the writer and the apply themselves report it while it runs
/// (council round 2 on #33): the order-table keys the writer changed, not a diff of the table, which also counts
/// MenuBarAgent's own renormalising; and whether a newer apply superseded it. Unset, nothing is recorded.
@MainActor
final class LayoutApplyReport {
    @TaskLocal static var current: LayoutApplyReport?
    #if DEBUG
        /// Tests: while set, the profile apply's lane refuses it, as when a newer apply has taken it, after noting
        /// the override the apply carried there (refusesLane), so a test sees what reached the lane.
        @TaskLocal static var laneRefusal: LaneRefusal?

        @MainActor
        final class LaneRefusal {
            /// The override each refused apply carried, in order (nil: a profile's own edit).
            private(set) var overrides: [ProfileEdit.Deferred?] = []
            private(set) var sources: [MenuBarItemManager.ApplySource] = []

            fileprivate func note(source: MenuBarItemManager.ApplySource, override: ProfileEdit.Deferred?) {
                sources.append(source)
                overrides.append(override)
            }
        }
    #endif

    /// Whether a test refuses the apply's lane (laneRefusal, Debug only); notes override if so.
    static func refusesLane(source: MenuBarItemManager.ApplySource, carrying override: ProfileEdit.Deferred?) -> Bool {
        #if DEBUG
            guard let laneRefusal else { return false }
            laneRefusal.note(source: source, override: override)
            return true
        #else
            return false
        #endif
    }

    /// Each key the writer changed, with its value before the writer's first change to it (nil: it had none).
    private(set) var firstFrom: [String: Double?] = [:]
    private(set) var superseded = false
    /// The apply's override couldn't read the bar once it held the lane, so nothing was armed or written.
    private(set) var barUnreadable = false
    private(set) var backupAliasUnproved = false
    private(set) var spacersKeptVisible: Set<UUID> = []

    /// The profile's checks at the point where the repair lane has excluded other edits.
    private let recheckAdmission: (() -> ProfileApplyResult.Refusal?)?
    /// After the profile commits synchronously, before the first order write or verification wait.
    var didCommit: (() -> Void)?
    private var verify: (() async -> ProfileApplyResult.LayoutVerdict)?
    private(set) var profileAdmissionRefusal: ProfileApplyResult.Refusal?
    private(set) var profileVerdict: ProfileApplyResult.LayoutVerdict?

    init(
        recheckAdmission: (() -> ProfileApplyResult.Refusal?)? = nil,
        verify: (() async -> ProfileApplyResult.LayoutVerdict)? = nil
    ) {
        self.recheckAdmission = recheckAdmission
        self.verify = verify
    }

    func setVerification(_ body: @escaping () async -> ProfileApplyResult.LayoutVerdict) {
        verify = body
    }

    func admitsProfileLayout() -> Bool {
        profileAdmissionRefusal = recheckAdmission?()
        return profileAdmissionRefusal == nil
    }

    /// Read while the layout's repair and cache gates are still held.
    func verifyProfileLayout() async {
        profileVerdict = await verify?()
    }

    func noteUnprovedBackupAlias() {
        backupAliasUnproved = true
    }

    func noteSpacersKeptVisible(_ ids: Set<UUID>) {
        spacersKeptVisible.formUnion(ids)
    }

    func apply(_ layout: MenuBarLayoutSnapshot, using manager: MenuBarItemManager) async -> Bool {
        await Self.$current.withValue(self) {
            await manager.applyProfileLayout(
                pinnedHidden: Set(layout.pinnedHiddenBundleIDs),
                pinnedAlwaysHidden: Set(layout.pinnedAlwaysHiddenBundleIDs),
                sectionOrder: layout.savedSectionOrder,
                itemSectionMap: layout.itemSectionMap ?? [:],
                itemOrder: layout.itemOrder ?? [:],
                groups: .land(layout.itemGroups),
                input: layout.spacerInput
            )
        }
    }

    var writtenKeys: Set<String> {
        Set(firstFrom.keys)
    }

    private(set) var orderOutcomes: [OrderWriteOutcome] = []
    private(set) var orderExclusions: Set<OrderPolicyExclusion> = []
    /// Concealed sections whose write dropped after its plan, with why (a-S5): a write the apply needed that never
    /// landed, so with no usable read the apply can't report success over it (refusedRequiredOrder).
    private(set) var droppedConcealedWrites: [MenuBarSectionName: ConcealedWriteDrop] = [:]

    func noteDroppedConcealedWrite(_ section: MenuBarSectionName, _ reason: ConcealedWriteDrop) {
        droppedConcealedWrites[section] = reason
    }

    func noteExclusion(_ limit: OrderPolicyLimit, scope: OrderPolicyExclusion.Scope) {
        orderExclusions.insert(OrderPolicyExclusion(limit: limit, scope: scope))
    }

    func noteOutcome(_ outcome: OrderWriteOutcome) {
        orderOutcomes.append(outcome)
        orderExclusions.formUnion(outcome.exclusions)
        for change in outcome.possiblyTouched + outcome.committed where firstFrom.index(forKey: change.key.rawValue) == nil {
            firstFrom[change.key.rawValue] = .some(change.from)
        }
    }

    /// Whether a write the profile needed was refused and nothing later wrote its key. With a usable read (keys, its
    /// required order rows) that is a planned change to one of keys: a key the write was asked for that needed no
    /// change isn't one, and the read shows where it is (N1). With no usable read (keys nil) it is any key an order
    /// write planned or was asked for (A-S3), or a concealed write that dropped (a-S5).
    func refusedRequiredOrder(in keys: Set<ItemKey>?) -> Bool {
        // A dropped concealed write never reached the store, so it has no planned row in keys: like an unproved refusal
        // (#413's N1 rule) it counts only with no usable read; with one, the comparison of its section decides (SF-2).
        if keys == nil, !droppedConcealedWrites.isEmpty { return true }
        var landed = Set<ItemKey>()
        for outcome in orderOutcomes.reversed() {
            landed.formUnion(outcome.committed.map(\.key))
            guard outcome.disposition == .refused else { continue }
            let planned = Set(outcome.planned.map(\.key))
            let required = keys.map(planned.intersection)
                ?? (outcome.operation?.writesOrder == true ? planned.union(outcome.requested) : [])
            if required.contains(where: { key in !landed.contains(key) && !orderExclusions.contains { $0.scope == .key(key) } }) {
                return true
            }
        }
        return false
    }

    /// How many of the keys the writer changed end with another value than the writer first found (table, read
    /// once it's done): a key written and put back isn't a change; one another pass moved meanwhile, which the
    /// writer then wrote, is.
    func changedKeys(after table: [String: Double]) -> Int {
        firstFrom.count { $0.value != table[$0.key] }
    }

    /// Called where applyProfileLayout gives up for a newer apply; returns what that apply returns there.
    static func superseded() -> Bool {
        current?.superseded = true
        return true
    }

    /// Called where applyProfileLayout gives up because its override couldn't read the bar in the lane.
    static func barUnreadable() -> Bool {
        current?.barUnreadable = true
        return true
    }
}
