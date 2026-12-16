//
//  LayoutBackups+App.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import MenuBarControlCore
import MenuBarModel

// MARK: - In the app

@MainActor
extension LayoutBackups {
    private static let diagLog = DiagLog(category: "LayoutBackups")

    /// Where items are on the bar now (barPlaces), nil when it can't be read; tests give their own.
    typealias Places = @MainActor ([MenuBarItem]) -> [String: BarPlace]?

    /// Tests: told of each backup a change asks for, whatever is then saved.
    @TaskLocal static var asked: BackupRequests?

    /// What the bar shows now, as a profile captures it (ProfileManager.currentLayoutSnapshot): the cache's
    /// observed order, transient widgets left out, with the pinned apps and the order table, and which of its
    /// Visible items MenuBarAgent draws on the bar. Throws when the bar can't be read (ProfileCaptureError).
    static func capture(_ reason: LayoutBackup.Reason, appState: AppState, places: Places = { barPlaces(of: $0) }) throws -> LayoutBackup {
        let snapshot = try appState.profileManager.currentLayoutSnapshot(from: appState)
        let table = MenuBarPositionStoreProvider.current.readRawPositions()
        var captured = backup(
            itemSectionMap: snapshot.itemSectionMap ?? [:],
            itemOrder: snapshot.itemOrder ?? snapshot.savedSectionOrder,
            pinnedHidden: snapshot.pinnedHiddenBundleIDs,
            pinnedAlwaysHidden: snapshot.pinnedAlwaysHiddenBundleIDs,
            table: table.isEmpty ? nil : table,
            reason: reason,
            build: Bundle.main.bundleIdentifier ?? "unknown",
            automatic: automatic
        )
        captured.spacers = snapshot.spacers
        let visible = Set(captured.itemSectionMap.filter { $0.value == MenuBarSectionName.visible.rawValue }.keys.map(MenuBarItemTag.canonicalPersistentIdentifier))
        let items = appState.itemManager.managedItems
        captured.drawn = places(items).map { places in
            items.filter { visible.contains($0.canonicalIdentifier) && places[$0.uniqueIdentifier] == .bar }.map(\.canonicalIdentifier).sorted()
        }
        return captured
    }

    /// What MenuBarAgent's bar shows for items: where each is (the store's own placement, MechanismPositionStore.barPlaces) and
    /// the bar window's frame, from one bar read and one table read for the whole batch; nil when the bar can't be read: while the
    /// system menu bar isn't drawn (auto-hidden, M2 S4), on a failed read, or on a read that lists nothing, as an auto-hidden
    /// bar's does (a drawn bar always lists the Clock).
    static func barRead(of items: [MenuBarItem], mechanism: MenuBarMechanism = .shared) -> BarRead? {
        guard mechanism.isLiveSystemAllowed, NSScreen.screens.first?.isSystemMenuBarDrawn() != false else { return nil }
        return MechanismPositionStore(mechanism: mechanism).barRead(of: items)
    }

    /// Where items are on the bar, as barRead's places; nil when the bar can't be read.
    static func barPlaces(of items: [MenuBarItem], mechanism: MenuBarMechanism = .shared) -> [String: BarPlace]? {
        barRead(of: items, mechanism: mechanism)?.places
    }

    /// The items backup had on the bar in Visible that aren't there once the restore has landed, read after
    /// MenuBarAgent has drawn it: from the cache (which lists overflowed items an app's own walk leaves out) and a
    /// fresh walk, placed by a fresh bar read. Also returns the items listed now, for the absent count.
    private static func offBarAfterRestore(of backup: LayoutBackup, appState: AppState) async -> (inOverflow: [String], offBar: [String], live: Set<String>) {
        guard backup.drawn?.isEmpty == false else {
            let live = Set(appState.itemManager.managedItems.map(\.canonicalIdentifier)).union(appState.spacerManager.spacers.map(\.identifier))
            return ([], [], live)
        }
        try? await Task.sleep(for: .milliseconds(600))
        let fresh = await MenuBarItem.getFreshMenuBarItemsForMove() ?? []
        let known = SettledEdit.merged(cached: appState.itemManager.managedItems, fresh: fresh)
        let live = Set(known.map(\.canonicalIdentifier)).union(appState.spacerManager.spacers.map(\.identifier))
        guard let places = barPlaces(of: known) else { return ([], [], live) }
        let found = offBar(of: backup, live: known, places: places)
        let name = { (item: MenuBarItem) in MenuBarItemDisplayName.displayName(for: item) }
        return (found.inOverflow.map(name), found.offBar.map(name), live)
    }

    /// Refuses up front when the change can't be written, so nothing is half done: without the table grant,
    /// while Rebrab stands down, or with a journal it can't read.
    /// How many restores and Rebuilds are running, from the request to the end: a swap pressed meanwhile is refused.
    private(set) static var applyingCount = 0

    static var isApplying: Bool {
        applyingCount > 0
    }

    /// Restore and Rebuild change nothing while the saved layout is held (#474): before the bar's read and any backup.
    static func refuseWhileLayoutHeld(_ appState: AppState) throws {
        if appState.menuBarManager.layoutHold != nil { throw RestoreError.layoutUnreadable }
    }

    /// Reset Layout's first step: refused while the saved layout is held (#474), before its backup and before the swap
    /// stops; else the backup of what it replaces.
    static func makeBeforeReset(appState: AppState) throws {
        try refuseWhileLayoutHeld(appState)
        makeBefore(.beforeReset, appState: appState)
    }

    static func preflight(_ mechanism: MenuBarMechanism = .shared) throws {
        if let reason = mechanism.standDownReason { throw RestoreError.stoodDown(reason) }
        guard mechanism.canWriteTable else { throw RestoreError.noTableGrant }
        guard mechanism.journal != nil else { throw RestoreError.journalUnreadable }
    }

    /// Restores the backup at url: checks it can be written, saves what the bar shows first (so the restore can be
    /// undone by restoring that one; the backup restored is never pruned by that save), then applies the backup as
    /// a profile is applied, one explicit edit through the one writer. Reports what the writer and the record say
    /// changed, and which of the backup's Visible items aren't on the bar now; it throws only when it couldn't run.
    /// Like Rebuild it refuses while the bar can't be read (places), at request time and in the lane: the writer's
    /// own read would then see no item drawn, and could write an overflowed item's key.
    static func restore(
        _ url: URL,
        appState: AppState,
        folder: URL? = nil,
        preflight check: () throws -> Void = { try preflight() },
        places: @escaping Places = { barPlaces(of: $0) }
    ) async throws -> Outcome {
        guard let backup = load(url, in: folder ?? directory()) else { throw RestoreError.unreadable }
        try refuseWhileLayoutHeld(appState)
        applyingCount += 1
        defer { applyingCount -= 1 }
        try check()
        guard places(appState.itemManager.managedItems) != nil else { throw barUnreadable() }
        // Until it ends, no save prunes the backup being restored: not its own, nor a profile apply's or a reset's.
        let targetLease = await BackupWriter.shared.acquireLease(for: url)
        do {
            let outcome = try await restoring(backup, from: url, appState: appState, folder: folder, check: check, places: places)
            await BackupWriter.shared.release(targetLease)
            return outcome
        } catch {
            await BackupWriter.shared.release(targetLease)
            throw error
        }
    }

    /// Nothing changes until the backup of what the bar shows is verified and leased (or there's no layout to lose), and
    /// then only in one turn of the lane in which the layout is still the one backed up (wringer 03#6).
    private static func restoring(
        _ backup: LayoutBackup, from url: URL, appState: AppState, folder: URL?, check: () throws -> Void, places: @escaping Places
    ) async throws -> Outcome {
        await settleBeforeBackup(appState.itemManager)
        let watch = PreimageWatch(appState: appState)
        defer { watch.cancel() }
        let empty = isGenuinelyEmpty(appState: appState)
        let undo = await makeBeforeWaiting(.beforeRestore, appState: appState, in: folder, acquireLease: true, places: places)
        defer { releaseAfterRepair(undo.lease) }
        try admitPreimage(undo, genuinelyEmpty: empty)
        let (applied, stopped) = try await inPreimageLane(appState: appState, watch: watch, check: check, places: places) { hold in
            try await applyMeasured(backup, appState: appState, source: .backupRestore, hold: hold, inLane: restoreLayout(backup, appState: appState, places: places))
        }
        var outcome = applied
        outcome.backupName = undo.recoverableURL?.lastPathComponent
        let found = await offBarAfterRestore(of: backup, appState: appState)
        outcome.absent = coverage(of: backup, listed: found.live).absent
        (outcome.inOverflow, outcome.offBar) = (found.inOverflow, found.offBar)
        diagLog.info(
            "Restored layout backup \(url.lastPathComponent): \(outcome.keysWritten) keys, \(outcome.sectionsChanged) sections, \(outcome.pinnedChanged) pinned, \(outcome.absent) not listed now, \(outcome.inOverflow.count) in the overflow, \(outcome.offBar.count) off the bar"
        )
        if let nothing = RestoreError.nothingChangedAfterRestore(outcome, stopped: stopped, manual: appState.settings.layout.menuBarArrangementMode == .manual) {
            throw nothing
        }
        return outcome
    }

    /// Tools' Rebuild Saved Layout, which brings back items stuck off the bar (MB-LAY-016, MB-SEC-064): saves what the
    /// bar shows, then writes the saved layout (the section controller's record) to the bar again as one explicit
    /// edit. It names as moved only items the bar read places on the bar out of the record's place, and stuck ones
    /// (rebuildMoved), and writes no Apple item's key. It refuses while the bar can't be read (places: auto-hidden,
    /// in full screen, a failed or an empty read), when it couldn't tell an overflowed item from a stuck one: at
    /// request time, taking no backup, and in the lane, arming and writing nothing. The backup is verified and leased
    /// before anything changes, a swapped bar included, and the swap is traded back in the apply's own turn of the
    /// lane, once the layout is still the one backed up (wringer 03#6).
    static func rebuild(
        appState: AppState,
        folder: URL? = nil,
        preflight check: () throws -> Void = { try preflight() },
        places: @escaping Places = { barPlaces(of: $0) }
    ) async throws -> Outcome {
        try refuseWhileLayoutHeld(appState)
        applyingCount += 1
        defer { applyingCount -= 1 }
        try check()
        let manager = appState.itemManager
        guard places(manager.managedItems) != nil else { throw barUnreadable() }
        // A record with nothing to write is said at once, asking for no backup; unless a swap is saved, which is traded
        // back (or kept, and said so) in the lane first.
        guard savedLayout(appState: appState) != nil || appState.menuBarManager.swap.hasSavedSwap else { throw RestoreError.noSavedLayout }
        await settleBeforeBackup(manager)
        let watch = PreimageWatch(appState: appState)
        defer { watch.cancel() }
        // A layout with a saved record or a saved swap isn't empty: only a verified backup admits it.
        let nothingToLose = isGenuinelyEmpty(appState: appState)
        let undo = await makeBeforeWaiting(.beforeRebuild, appState: appState, in: folder, acquireLease: true, places: places)
        defer { releaseAfterRepair(undo.lease) }
        try admitPreimage(undo, genuinelyEmpty: nothingToLose)
        var outcome = try await inPreimageLane(appState: appState, watch: watch, check: check, places: places) { hold in
            try await rebuildInLane(appState: appState, hold: hold, places: places)
        }.value
        outcome.backupName = undo.recoverableURL?.lastPathComponent
        return outcome
    }

    /// Rebuild's turn of the lane, its backup secured: a swapped bar is traded back first, with no order write, as Reset
    /// Settings and Restore Original Layout do, since the record written as it is would make the swap the layout with no
    /// swap left to undo; a swap that can't be is kept, and nothing is written over it (wringer 01#3). Then the record, as
    /// it is now, is written, unless the trade back's waits let a settle start or a ⌘-drag's membership reading be
    /// scheduled: either can enter the lane, so neither is waited for, and Rebuild stops. The trade back's own commit
    /// announces on the watch, so the watch isn't asked again. Once a swap was traded back, whatever stops Rebuild says
    /// so (tradedBack), since the bar did change.
    private static func rebuildInLane(appState: AppState, hold: RepairLane.Hold, places: @escaping Places) async throws -> Outcome {
        let manager = appState.itemManager
        let swapped = appState.menuBarManager.swap.hasSavedSwap
        switch await appState.menuBarManager.tradeSwapBack(appState: appState, holding: hold) {
        case .done: break
        case .keptForLater: throw RestoreError.swapKept(String(localized: "layout control isn’t running yet"))
        case let .refused(reason): throw RestoreError.swapKept(reason)
        }
        do {
            try refuseWhileSettling(manager)
            guard let saved = savedLayout(appState: appState) else { throw RestoreError.noSavedLayout }
            // Nothing suspends from the trade back's commit to the edit's read in the apply, so no cache pass refiles the
            // cache in between: rebuildMoved always reads the sections the cache had before the trade back.
            let outcome = try await applyMeasured(saved, appState: appState, source: .rebuildSavedLayout, hold: hold, inLane: rebuildEdit(appState: appState, places: places))
            guard !outcome.changedNothing else {
                throw RestoreError.nothingChanged(manualVisible: appState.settings.layout.menuBarArrangementMode == .manual)
            }
            return outcome
        } catch let error as RestoreError where swapped {
            throw RestoreError.tradedBack(then: error)
        }
    }

    /// The section controller's record and the pins, as Rebuild writes them; nil when there's nothing to write: a record
    /// with nothing in it, or with no order (an apply with no order arms the profile state and then skips).
    private static func savedLayout(appState: AppState) -> LayoutBackup? {
        let controller = appState.menuBarManager.sectionController
        let manager = appState.itemManager
        guard !controller.sectionAssignment.isEmpty || !controller.sectionItemOrder.isEmpty else { return nil }
        let saved = backup(
            itemSectionMap: controller.sectionAssignment.mapValues(\.rawValue),
            itemOrder: Dictionary(uniqueKeysWithValues: controller.sectionItemOrder.map { ($0.key.rawValue, $0.value) }),
            pinnedHidden: Array(manager.pinnedHiddenBundleIDs),
            pinnedAlwaysHidden: Array(manager.pinnedAlwaysHiddenBundleIDs),
            table: nil,
            reason: .beforeRebuild,
            build: Bundle.main.bundleIdentifier ?? "unknown"
        )
        return saved.itemCount > 0 && !saved.itemOrder.isEmpty ? saved : nil
    }

    /// The refusal for a bar that can't be read, saying how to fix it when macOS hides the bar.
    static func barUnreadable() -> RestoreError {
        .barUnreadable(hidden: NSScreen.screens.first?.isSystemMenuBarDrawn() == false)
    }

    /// Applies a layout as a profile's is applied, in the caller's turn of the lane (inPreimageLane, which stopped a swap in
    /// flight and a profile apply still running before it waited, as ProfileManager.applyProfile does; the swap ends once
    /// the layout commits: commitProfileLayout); reports the keys the writer wrote (LayoutApplyReport) whose value
    /// differs once it's done (not MenuBarAgent's own renormalising, nor a key written and then put back), the items
    /// that show in another section, and the pinned apps that changed. Throws when a newer apply superseded it
    /// or the apply couldn't run, or the bar couldn't be read once it held the lane. The apply arms and commits the
    /// layout lane gives once it holds the lane (Rebuild's, or the restored backup's), and what changed is measured
    /// from that moment too.
    private static func applyMeasured(
        _ backup: LayoutBackup,
        appState: AppState,
        source: MenuBarItemManager.ApplySource,
        hold: RepairLane.Hold,
        inLane lane: @escaping ProfileEdit.Deferred
    ) async throws -> Outcome {
        let controller = appState.menuBarManager.sectionController
        let manager = appState.itemManager
        let before = Before()
        let measured: ProfileEdit.Deferred = { [appState] in
            guard let layout = lane() else { return nil }
            // Where each item the layout or the record names shows now: an item recorded for the first time where
            // it already shows hasn't changed section.
            let controller = appState.menuBarManager.sectionController
            let named = Set(controller.sectionAssignment.keys).union(layout.itemSectionMap.keys)
            before.shown = Dictionary(uniqueKeysWithValues: named.map { ($0, controller.section(for: $0)) })
            before.pinned = (appState.itemManager.pinnedHiddenBundleIDs, appState.itemManager.pinnedAlwaysHiddenBundleIDs)
            before.spacers = appState.spacerManager.spacers
            return layout
        }
        let store = MenuBarPositionStoreProvider.current
        let report = LayoutApplyReport()
        let didRun = await LayoutApplyReport.$current.withValue(report) {
            await manager.applyProfileLayout(
                pinnedHidden: Set(backup.pinnedHiddenBundleIDs),
                pinnedAlwaysHidden: Set(backup.pinnedAlwaysHiddenBundleIDs),
                sectionOrder: backup.itemOrder,
                itemSectionMap: backup.itemSectionMap,
                itemOrder: backup.itemOrder,
                source: source,
                override: measured,
                existingHold: hold
            )
        }
        if report.backupAliasUnproved { throw RestoreError.spacerAliasUnproved }
        if report.barUnreadable { throw barUnreadable() }
        if Task.isCancelled || report.superseded { throw RestoreError.cancelled }
        guard didRun else { throw RestoreError.nothingChanged(manualVisible: false) }
        let pinned = before.pinned.hidden.symmetricDifference(manager.pinnedHiddenBundleIDs)
            .union(before.pinned.alwaysHidden.symmetricDifference(manager.pinnedAlwaysHiddenBundleIDs)).count
        let tableAfter = store.readRawPositions()
        return Outcome(
            keysWritten: report.changedKeys(after: tableAfter),
            sectionsChanged: sectionsChanged(before.shown) { controller.section(for: $0) },
            pinnedChanged: pinned,
            absent: 0,
            spacersKeptVisible: report.spacersKeptVisible.isEmpty ? nil : report.spacersKeptVisible.count,
            spacersChanged: before.spacers != appState.spacerManager.spacers ? true : nil
        )
    }
}

extension LayoutBackups {
    /// How many items show in another section now than they did (shownBefore).
    nonisolated static func sectionsChanged(_ shownBefore: [String: MenuBarSectionName], now: (String) -> MenuBarSectionName) -> Int {
        shownBefore.count { now($0.key) != $0.value }
    }

    /// What an apply found once it held the lane, to measure its change against.
    @MainActor
    final class Before {
        var shown: [String: MenuBarSectionName] = [:]
        var spacers: [MenuBarSpacer] = []
        var pinned: (hidden: Set<String>, alwaysHidden: Set<String>) = ([], [])
    }

    /// The backups a change asked for, in order (tests).
    @MainActor
    final class BackupRequests {
        var reasons: [LayoutBackup.Reason] = []
        /// A backup to save instead of the capture (tests: a capture with items, so the save prunes).
        var seed: LayoutBackup?
    }
}
