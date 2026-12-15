//
//  OrganizeRun.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControlCore
import MenuBarModel

/// MB-SEC-038: one Organize, its undo and its undo step, with what they read and write passed in (Gates, Environment),
/// so tests run this same code against a fake table and the app against the live bar (MenuBarItemManager.organizeNow).
@MainActor
enum OrganizeRun {
    private static let diagLog = DiagLog(category: "OrganizeRun")

    /// What has to hold before Organize or its undo touches the bar, read when it's asked for.
    struct Gates {
        /// Whether Rebrab's own controller arranges the bar.
        var underRebrab: Bool
        var canWriteTable: Bool
        var stoodDown: Bool
        var screenLocked: Bool
        /// Whether the system bar is slid away (HiddenBarGate): an explicit write is refused then.
        var barHidden: Bool
        /// Whether a reveal's room is in force (MB-SEC-045): the Visible items it hides are in the table but not drawn, so
        /// a run would plan around them (#132 r3).
        var roomInForce = false

        /// Why Organize may not run now, or nil.
        var refusal: String? {
            if !underRebrab || !canWriteTable || stoodDown { return OrganizeNow.notInControl }
            if screenLocked { return OrganizeNow.screenLocked }
            if barHidden { return HiddenBarGate.refusal.message }
            if roomInForce { return OrganizeNow.roomInForce }
            return nil
        }

        /// Why the undo may not run now, and whether the step is kept (a refusal that passes) or let go (a stand-down).
        /// The undo puts values back with no bar read (HiddenBarGate.isExempt), so a hidden bar doesn't stop it.
        var undoRefusal: UndoResult? {
            if stoodDown { return .dropped(OrganizeNow.notInControl) }
            if !underRebrab || !canWriteTable { return .kept(OrganizeNow.notInControl) }
            if screenLocked { return .kept(OrganizeNow.screenLocked) }
            return nil
        }
    }

    /// One fresh read inside the lane: the walk (plus cached items it doesn't list), where the store places each item on
    /// the bar, each item's key, and the table's raw values, all from the same read.
    struct Read {
        var items: [MenuBarItem]
        /// By unique identifier, as the store's placement gives it.
        var places: [String: MechanismPositionStore.BarPlace]
        /// By canonical identifier.
        var keys: [String: String]
        var values: [String: Double]
        /// The displays an item's centre must be on to count as on the bar. Nil reads the live ones
        /// (`BarAxis.liveDisplayBounds()`) as `drawn` is read; tests give a fixed bar, so they don't depend on the main display.
        var displays: [CGRect]?

        /// The items the bar draws: placed on the bar, not parked off its band, and not Rebrab's own controls.
        var drawn: [MenuBarItem] {
            MenuBarItem.sortByLeadingEdge(items.filter {
                places[$0.uniqueIdentifier] == .bar
                    && !$0.isParkedOffMenuBarBand(among: items, screens: displays ?? BarAxis.liveDisplayBounds())
                    && !$0.isControlItem
            })
        }
    }

    /// How a section's order is written: a drawn section (Visible, or a revealed one) through the order apply a Layout
    /// edit runs, with the target as its override; a concealed one through the concealed write, which writes the record
    /// and, in an explicit edit, only the hidden items the edit moved (OverflowOrderPolicy.mayWriteHidden).
    enum WritePath: Equatable {
        case drawn(orderOverride: [MenuBarSectionName: [String]], whileRevealing: MenuBarSectionName?)
        /// The concealed write takes the target too, so a member with no key that the record lists can't make it plan
        /// a key Organize didn't name (DeepSeek, #141 round 3).
        case concealed(order: [String])

        static func path(for section: MenuBarSectionName, target: [String], revealed: MenuBarSectionName?) -> WritePath {
            guard !OverflowOrderPolicy.isConcealed(section, revealed: revealed) else { return .concealed(order: target) }
            return .drawn(orderOverride: [section: target], whileRevealing: section == .visible ? nil : revealed)
        }
    }

    /// The app's two section writers, as closures, so the routing to them can be tested (Opus, #141 round 3).
    struct Writers {
        /// applySectionItemOrder(sections: [section], whileRevealing:, orderOverride:, reason:, permit:).
        var drawn: @MainActor (MenuBarSectionName, [MenuBarSectionName: [String]], MenuBarSectionName?, LayoutChangeReason, borrowing StoreWritePermit) async -> Void
        /// writeConcealedOrderNow(in: section, order:).
        var concealed: @MainActor (MenuBarSectionName, [String]) async -> Void
    }

    /// One section's write, routed by its path: a drawn section through the order apply as a user's reorder (allowed in
    /// Manual), a concealed one through the concealed write.
    static func write(_ section: MenuBarSectionName, _ path: WritePath, permit: borrowing StoreWritePermit, writers: Writers) async {
        switch path {
        case let .drawn(orderOverride, whileRevealing):
            await writers.drawn(section, orderOverride, whileRevealing, .userReorder, permit)
        case let .concealed(order):
            await writers.concealed(section, order)
        }
    }

    struct Environment {
        /// The store the edit writes through; read inside the explicit edit (MenuBarPositionStoreProvider.forLayoutEdit).
        var store: @MainActor () -> PermittedPositionStore
        /// One fresh, consistent read of the bar and the table; nil when either couldn't be read.
        var read: @MainActor () async -> Read?
        /// Writes one section as the edit, by its path, under the run's lane hold.
        var write: @MainActor (_ section: MenuBarSectionName, _ path: WritePath, _ read: Read, _ permit: borrowing StoreWritePermit) async -> Void
        /// Records a self-write and asks MenuBarAgent to consume it (commitPreferredPositionWrite).
        var commit: @MainActor () -> Void
        /// Calls drift correction off: after an undo the bar disagrees with the record on purpose.
        var callOffDrift: @MainActor () -> Void
        /// Refreshes the item cache, outside the lane.
        var refreshCache: @MainActor () async -> Void
        /// Called when the undo is asked for, before it waits for the lane, so its commit supersedes only the concealed
        /// writes queued before then: an edit made while it waits keeps its write, which lands after the undo's (N1).
        var noteUndoRequested: @MainActor () -> Void = {}
    }

    enum Outcome: Equatable {
        case organized(moved: Int, unmoved: Int)
        /// Nothing out of place among the members it compared; unchecked counts the recorded members it couldn't compare
        /// (folded or parked, not live, or unkeyed), so Layout doesn't say the whole bar is in order when it isn't known.
        case alreadyInOrder(unchecked: Int)
        /// A concealed section changed after the run read the record, so its target wasn't written and the newer edit's
        /// own write lands (B1). moved counts what was written in other sections.
        case sectionChanged(moved: Int)
        case refused(String)
    }

    /// What an undo did. A kept step stays on the undo stack (the refusal can pass); a dropped one is let go, with the
    /// note, so it doesn't sit above the edits beneath it.
    enum UndoResult: Equatable {
        case done
        /// Kept, with a ledger of only what's left for the retry when part of it was put back (Opus, #141 round 3).
        case kept(String, retry: OrganizeNow.Written? = nil)
        case dropped(String)
    }

    /// One section's out-of-place items (canonical), the ones with no keyed anchor (left where they are), the order to
    /// write (as the read's identifiers), and how many recorded members it couldn't compare: all of them when fewer than
    /// two could be, the rule that keeps an all-folded read from saying "in order".
    struct Plan: Equatable {
        var outOfPlace: Set<String>
        var unanchored: Set<String>
        var target: [String]
        var unchecked = 0
    }

    /// Each section's plan, and whether any section had enough of its members in the read to compare. A drawn section is
    /// compared by the bar's drawn order, which leaves out what macOS folded or parked; a concealed one by its members'
    /// table values. An item the read doesn't place or key is in only one order, so it isn't named.
    static func plans(
        recorded: [MenuBarSectionName: [String]],
        revealed: MenuBarSectionName?,
        read: Read
    ) -> (plans: [MenuBarSectionName: Plan], compared: Bool) {
        let byCanonical = Dictionary(read.items.map { ($0.canonicalIdentifier, $0.uniqueIdentifier) }, uniquingKeysWith: { first, _ in first })
        var plans: [MenuBarSectionName: Plan] = [:]
        var anyCompared = false
        for section in MenuBarSectionName.allCases {
            var seen = Set<String>()
            let order = (recorded[section] ?? []).map(MenuBarItemTag.canonicalPersistentIdentifier).filter { seen.insert($0).inserted }
            guard order.count > 1 else { continue }
            let inTable = OrganizeNow.tableOrder(of: order, keyOf: { read.keys[$0] }, values: read.values)
            let drawn = !OverflowOrderPolicy.isConcealed(section, revealed: revealed)
            let compared = drawn ? read.drawn.map(\.canonicalIdentifier).filter(seen.contains) : inTable
            anyCompared = anyCompared || compared.count > 1
            let outOfPlace = OrganizeNow.outOfPlace(recorded: order, current: compared)
            let target = OrganizeNow.target(recorded: order, current: inTable, outOfPlace: outOfPlace, anchors: Set(compared))
            plans[section] = Plan(
                outOfPlace: outOfPlace.subtracting(target.unanchored),
                unanchored: target.unanchored,
                target: target.order.map { byCanonical[$0] ?? $0 },
                unchecked: compared.count > 1 ? order.count - Set(compared).count : order.count
            )
        }
        return (plans, anyCompared)
    }

    /// One Organize, as one explicit edit under one user lane hold, so the table it reads before and after is its own
    /// write's, and the record is read inside the lane (recorded; nil while a ⌘-drag isn't mirrored yet). Returns what it
    /// wrote, for the undo step, when it wrote anything.
    static func run(
        recorded: @escaping @MainActor () -> [MenuBarSectionName: [String]]?,
        revisions: @escaping @MainActor () -> [MenuBarSectionName: UInt64],
        revealed: @escaping @MainActor () -> MenuBarSectionName?,
        repairs: RepairOrchestrator,
        environment: Environment
    ) async -> (Outcome, OrganizeNow.Written?) {
        await ExplicitLayoutEdit.$isActive.withValue(true) {
            guard let hold = await repairs.enterForUserEdit() else {
                return (.refused(Task.isCancelled ? OrganizeNow.cancelled : OrganizeNow.busy), nil)
            }
            defer { repairs.leave(hold) }
            return await RepairLane.$ambient.withValue(hold) {
                guard let recorded = recorded() else { return (.refused(OrganizeNow.recordBehind), nil) }
                // Read with the record, with no await between: a concealed write checks its section against these (B1).
                let revisionsAtRead = revisions()
                let store = environment.store()
                let before = store.readRawPositions()
                // No read of the bar or the table is never "nothing folded": nothing is named, and nothing is written.
                guard !before.isEmpty, let read = await environment.read(), !read.items.isEmpty, !read.values.isEmpty else {
                    return (.refused(OrganizeNow.barUnreadable), nil)
                }
                let revealedNow = revealed()
                let (plans, compared) = Self.plans(recorded: recorded, revealed: revealedNow, read: read)
                let named = Set(plans.values.flatMap(\.outOfPlace))
                let unanchored = plans.values.reduce(0) { $0 + $1.unanchored.count }
                guard !named.isEmpty else {
                    // A read in which no section had two members to compare (every one folded, say) can't say "in order".
                    guard compared else { return (.refused(OrganizeNow.barUnreadable), nil) }
                    if unanchored > 0 { return (.refused(OrganizeNow.nothingMoved), nil) }
                    return (.alreadyInOrder(unchecked: plans.values.reduce(0) { $0 + $1.unchecked }), nil)
                }
                let report = LayoutApplyReport()
                await LayoutApplyReport.$current.withValue(report) {
                    await OrganizeWriteScope.$revisions.withValue(revisionsAtRead) {
                        await OrganizeWriteScope.$named.withValue(named) {
                            await OrganizeWriteScope.$resolved.withValue(Set(named.compactMap { read.keys[$0] })) {
                                await EditScope.$moved.withValue(EditScope.moved.union(named)) {
                                    for section in MenuBarSectionName.allCases {
                                        guard let plan = plans[section], !plan.outOfPlace.isEmpty else { continue }
                                        let path = WritePath.path(for: section, target: plan.target, revealed: revealedNow)
                                        await environment.write(section, path, read, StoreWritePermit(hold))
                                    }
                                }
                            }
                        }
                    }
                }
                let changedUnderneath = report.droppedConcealedWrites.values.contains(.sectionChanged)
                let itemOfKey = Dictionary(named.compactMap { item in read.keys[item].map { ($0, item) } }, uniquingKeysWith: { first, _ in first })
                let afterTable = store.readRawPositions()
                let written = OrganizeNow.Written(firstFrom: report.firstFrom, beforeTable: before, afterTable: afterTable, items: itemOfKey)
                // Named items but nothing written is a refusal, never "Already in order".
                guard !written.changed.isEmpty else {
                    return (changedUnderneath ? .sectionChanged(moved: 0) : .refused(OrganizeNow.nothingMoved), nil)
                }
                let moved = named.filter { read.keys[$0].map(written.changed.contains) == true }.count
                if changedUnderneath { return (.sectionChanged(moved: moved), afterTable.isEmpty ? nil : written) }
                // No read of what Organize left (an empty read is a failed one) leaves nothing to check an undo against:
                // no step is registered (Opus, #141 round 3).
                return (.organized(moved: moved, unmoved: named.count - moved + unanchored), afterTable.isEmpty ? nil : written)
            }
        }
    }

    /// Undoes one Organize and checks that it did, or says why it can't. Only once something was put back is
    /// MenuBarAgent asked to consume the write, drift correction called off (the bar disagrees with the record on
    /// purpose) and the cache refreshed, outside the lane.
    static func undo(_ written: OrganizeNow.Written, gates: Gates, repairs: RepairOrchestrator, environment: Environment) async -> UndoResult {
        if let refusal = gates.undoRefusal { return refusal }
        let result: UndoResult = await ExplicitLayoutEdit.$isActive.withValue(true) {
            environment.noteUndoRequested()
            guard let hold = await repairs.enterForUserEdit() else { return .kept(Task.isCancelled ? OrganizeNow.cancelled : OrganizeNow.busy) }
            defer { repairs.leave(hold) }
            let store = environment.store()
            let current = store.readRawPositions()
            // An empty read is a failed one (the table always holds the Clock and Control Center): keep the step.
            guard !current.isEmpty else { return .kept(OrganizeNow.barUnreadable) }
            let plan = OrganizeNow.undoPlan(written, current: current)
            diagLog.info("Organize undo: \(written.changed.count) changed key(s), \(written.added.count) added; plan \(Self.name(of: plan))")
            // What each key should read once the undo has written: its earlier value, or no entry for a key Organize added.
            let expected: [String: Double?]
            switch plan {
            case let .refused(reason):
                return .dropped(reason)
            case .exact:
                // Only the keys Organize changed get their values back, and only the ones it added are removed.
                store.rollBack(written.changed, to: written.before, permit: StoreWritePermit(hold))
                expected = Dictionary(uniqueKeysWithValues: written.changed.map { ($0, written.before[$0]) })
            case let .byOrder(values):
                // Recorded order put back with no bar read, as the rollback is: not held back while the bar is hidden.
                _ = HiddenBarGate.$isExempt.withValue(true) { store.patchPositions(values, permit: StoreWritePermit(hold)) }
                if !written.added.isEmpty { _ = store.removePositions(Set(written.added), permit: StoreWritePermit(hold)) }
                expected = values.mapValues { Optional($0) }.merging(written.added.map { ($0, nil) }) { $1 }
            }
            let now = store.readRawPositions()
            let landed = expected.filter { now[$0.key] == $0.value }
            // Only what this attempt wrote counts: a retry that writes nothing doesn't commit, or say "partly", again.
            let wrote = landed.filter { current[$0.key] != $0.value }
            guard !wrote.isEmpty else {
                return landed.count == expected.count ? .done : .kept(OrganizeNow.undoNotWritten)
            }
            environment.commit()
            environment.callOffDrift()
            guard landed.count < expected.count else { return .done }
            // What's left, as an exact ledger: the retry writes those values as they are (Opus, #141 round 3).
            let left = OrganizeNow.Written(
                firstFrom: expected,
                beforeTable: now.merging(expected.compactMapValues { $0 }) { $1 },
                afterTable: now,
                items: written.items
            )
            return .kept(OrganizeNow.undoPartly, retry: left)
        }
        if Self.putBackSomething(result) { await environment.refreshCache() }
        diagLog.info("Organize undo: \(Self.name(of: result))")
        return result
    }

    private static func name(of plan: OrganizeNow.UndoPlan) -> String {
        switch plan {
        case .exact: "exact"
        case let .byOrder(values): "by order (\(values.count) value(s))"
        case .refused: "refused"
        }
    }

    /// Whether the undo put anything back: done, or kept with a ledger of what's left.
    private static func putBackSomething(_ result: UndoResult) -> Bool {
        switch result {
        case .done: true
        case let .kept(_, retry): retry != nil
        case .dropped: false
        }
    }

    private static func name(of result: UndoResult) -> String {
        switch result {
        case .done: "done"
        case .kept: "kept"
        case .dropped: "dropped"
        }
    }
}

/// The undo target of one Organize, so a refused undo can remove its own redo and nothing else.
@MainActor
final class OrganizeUndoToken {}
