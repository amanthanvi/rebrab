//
//  SwapController+Reconcile.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// How a trade back for Reset Settings, Restore Original Layout or Rebuild ended (wringer 01#3). Only `done` means
/// no swap is left: a swap that couldn't be traded back keeps its memory and the Swapped flag.
nonisolated enum SwapBackResult: Equatable, Sendable {
    /// No swap was on, or it was traded back, read back from the saved section record, and cleared.
    case done
    /// The section controller isn't running (Reduced Mode, or before setup): the swap was kept for later.
    case keptForLater
    /// A swap is saved, but trading it back couldn't be done or proved; it was kept. The reason reads inside a sentence.
    case refused(String)
}

extension SwapController {
    /// A swap left by a quit or a crash (wringer 01#3). The Swapped flag settles what it proves (settledByFlag); the rest
    /// is settled only on positive evidence from the sections: the swap's commit fully landed or fully didn't, leaving out
    /// what the user moved; the swap back's layout is the saved record's, membership and order, or it still has work to
    /// do. A Swapped memory with the flag off (a quit inside clear()) is a swap still to trade back if an item the swap
    /// moved, and the user didn't, is still swapped, and gone otherwise. Corrupt or newer bytes, an unreadable layout and
    /// partial evidence keep the memory and refuse, saying why; nil once settled or when nothing needs settling.
    @discardableResult
    func reconcile(_ env: SwapEnvironment) -> SwapBackResult? {
        let state = SwapMemory.loadState()
        if let reason = Self.unusableReason(state) { return .refused(reason) }
        guard let memory = state.memory, memory.phase != .swapped || !isSwapped else { return nil }
        if settledByFlag(memory) { return nil }
        guard let layout = env.layout() else { return .refused(Self.layoutUnreadReason) }
        switch memory.phase {
        case .swapping:
            if SwapSections.fullySwapped(memory, layout: layout) {
                markSwapped()
            } else if SwapSections.fullyBefore(memory, layout: layout) {
                clear()
            } else {
                return .refused(Self.unsettledReason)
            }
        case .swappingBack:
            return settleSwappingBack(memory, layout: layout, env: env)
        case .swapped:
            if SwapSections.unprotectedStillSwapped(memory, sectionMap: layout.sectionMap) {
                isSwapped = true
            } else {
                clear()
            }
        }
        return nil
    }

    /// What the flag proves. It goes off only once a swap back's record read back as traded (Swap Back's `.traded`, then
    /// its memory goes), or inside clear(); it goes on only once the swap's commit returned. So a swap back with the flag
    /// off was proved, or replaced, before a quit kept its memory: it goes, whatever the record shows since (the order
    /// mirrored, an item placed, a Layout edit), as main cleared it. A swap with the flag on committed: it's swapped (R462
    /// B1, S4). Whether it settled the memory.
    private func settledByFlag(_ memory: SwapMemory) -> Bool {
        switch (memory.phase, isSwapped) {
        case (.swappingBack, false):
            clear()
        case (.swapping, true):
            markSwapped()
        default:
            return false
        }
        return true
    }

    /// A swap back the flag says didn't finish, a quit having come between its commit and its check (one the check finds
    /// unsaved is Swapped again at once, R462 F1): done once the saved record holds its layout, as env.verifyCommitted
    /// reads it (by what it traded, for a memory saved without one); to do again when the running controller shows the
    /// trade but its record wasn't saved, or an item the swap moved, and the user didn't, is still swapped.
    private func settleSwappingBack(_ memory: SwapMemory, layout: SwapLayout, env: SwapEnvironment) -> SwapBackResult? {
        let landed: Bool
        var unsaved = false
        if let map = memory.tradedBackMap, let order = memory.tradedBackOrder {
            let traded = SwapSections.TradeBack(sectionMap: map, order: order)
            landed = env.verifyCommitted(traded)
            unsaved = !landed && SwapSections.matches(expected: traded, actual: layout)
        } else {
            landed = SwapSections.tradedBackLanded(memory, sectionMap: layout.sectionMap)
        }
        if landed {
            clear()
        } else if unsaved || SwapSections.unprotectedStillSwapped(memory, sectionMap: layout.sectionMap) {
            markSwapped()
        } else {
            return .refused(Self.unsettledReason)
        }
        return nil
    }

    /// The swap stands: its memory, with the map it was made by, which the next trade back is worked out from, and the flag.
    func markSwapped() {
        SwapMemory.update { $0.phase = .swapped }
        isSwapped = true
    }

    /// Whether a swap is saved: the flag, a memory, or bytes that must be kept. An older version's memory alone isn't.
    var hasSavedSwap: Bool {
        let state = SwapMemory.loadState()
        return isSwapped || state.memory != nil || state.isUnusable
    }

    /// Reset Settings, Restore Original Layout and Rebuild Saved Layout: the section record isn't reset, so a swapped bar is
    /// traded back first, with no order write, and the swap is cleared once the record reads back as traded (wringer
    /// 01#3). A ⌘-drag's membership reading still scheduled is let finish, and a phase left mid-commit is reconciled,
    /// before anything is prepared or committed. It trades in the lane profile applies, restores and Rebuild commit in.
    /// What the user moved stays, as at a swap back, and so do the arriving items an unread grab may have moved (every
    /// one, when the bar's order can't be read). Without a memory, or with an older version's, it trades the two groups
    /// back as the saved section record holds them (unrecordedBase). Refused, keeping the memory and the flag, when the
    /// memory is corrupt or newer, the layout or the saved record can't be read, the evidence is partial, or the record
    /// doesn't read back as traded. The caller keeps the memory instead while the controller is inert
    /// (MenuBarManager.tradeSwapBack).
    @discardableResult
    func tradeBackAndClear(_ env: SwapEnvironment) async -> SwapBackResult {
        // First: while the saved layout is held nothing commits, so a saved swap is kept with nothing settled, prepared or
        // written, and the way out is Set Aside (#474).
        if let newer = env.layoutHeld(), hasSavedSwap { return .refused(HeldLayoutText.tradeBackRefused(newer: newer)) }
        stop()
        await env.membershipSettled()
        if let refused = reconcile(env) { return refused }
        guard hasSavedSwap else { return .done }
        guard let leave = await env.enterLane() else { return .refused(Self.laneReason) }
        defer { leave() }
        // A commit while this waited for the lane is read again.
        if let refused = reconcile(env) { return refused }
        guard hasSavedSwap else { return .done }
        // Read before prepare(), so a refusal closes no reveal and pauses no pending Layout apply.
        guard env.layout() != nil else { return .refused(Self.layoutUnreadReason) }
        let unreadKept = await Self.unreadGrabKept(env)
        let prepared = env.prepare()
        Self.noteMovedByUser(prepared)
        guard let layout = env.layout() else {
            env.restorePrepared(prepared, false)
            return .refused(Self.layoutUnreadReason)
        }
        return commitTradeBack(layout, unreadKept: unreadKept, prepared: prepared, env: env)
    }

    /// Saves the swap back's phase and whole layout, commits it, and clears the swap only once the saved record holds it;
    /// one it doesn't is Swapped again at once, so a record change before the retry can't leave it unsettled (R462 F1).
    /// Bytes that turned unusable while it waited refuse, and what was prepared is let go, as for an unreadable layout.
    private func commitTradeBack(_ layout: SwapLayout, unreadKept: Set<String>?, prepared: Set<String>, env: SwapEnvironment) -> SwapBackResult {
        let state = SwapMemory.loadState()
        if let reason = Self.unusableReason(state) {
            env.restorePrepared(prepared, false)
            return .refused(reason)
        }
        let traded: SwapSections.TradeBack
        if let memory = state.memory {
            let kept = unreadKept ?? Set(SwapSections.arriving(memory).map(MenuBarItemTag.canonicalPersistentIdentifier))
            traded = SwapSections.tradeBack(memory, sectionMap: layout.sectionMap, order: layout.order, keeping: kept, canHide: env.canHide)
            let changed = traded.sectionMap.filter { layout.sectionMap[$0.key] != $0.value }
            SwapMemory.update {
                $0.phase = .swappingBack
                $0.tradedBack = changed
                $0.tradedBackMap = traded.sectionMap
                $0.tradedBackOrder = traded.order
            }
        } else {
            guard let base = Self.unrecordedBase(layout, saved: env.savedRecord()) else {
                env.restorePrepared(prepared, false)
                return .refused(Self.savedRecordUnreadReason)
            }
            let groups = Self.groupsTraded(base, canHide: env.canHide)
            traded = SwapSections.TradeBack(sectionMap: groups.sectionMap, order: groups.order)
        }
        _ = env.commit(SwapLayout(sectionMap: traded.sectionMap, order: traded.order))
        guard env.verifyCommitted(traded) else {
            markSwapped()
            return .refused(Self.unsavedReason)
        }
        clear()
        return .done
    }

    /// What a trade back with no memory trades (R462 F2): the layout the saved section record holds, not the running
    /// controller's, which may already show a trade back whose save was dropped; trading that again would swap the bar
    /// back in. An item the record doesn't list is read where layout shows it. Layout itself when its record is the one
    /// saved, or none was ever saved; nil when the saved record can't be read.
    static func unrecordedBase(_ layout: SwapLayout, saved: SwapSavedRecord) -> SwapLayout? {
        switch saved {
        case .running:
            return layout
        case .unreadable:
            return nil
        case let .saved(record):
            let merged = SwapSections.fromRecord(record.order, snapshot: layout.order) {
                record.sectionMap[$0] ?? layout.sectionMap[$0] ?? MenuBarSectionName.visible.rawValue
            }
            return SwapLayout(sectionMap: merged.sectionMap, order: merged.order)
        }
    }

    /// Whether a profile, a backup restore or a reset that committed its own layout on controller may end the swap:
    /// only a running controller whose record was saved as committed (wringer 01#3). An inert one keeps the swap.
    static func replacementCommitted(on controller: any MenuBarSectionControlling) -> Bool {
        guard controller.isOperational else { return false }
        guard let rebrab = controller as? RebrabSectionController else { return true }
        // A held saved layout was replaced by nothing (#474): fails closed, though its callers are refused first.
        guard !rebrab.isLayoutHeld else { return false }
        guard let saved = SectionLayoutRecord.load(from: rebrab.defaults) else {
            return rebrab.record.assignment.isEmpty && rebrab.record.order.values.allSatisfy(\.isEmpty)
        }
        return saved == rebrab.record
    }

    /// Why saved bytes are kept as they are; nil when they can be used or there are none.
    static func unusableReason(_ state: SwapMemory.LoadState) -> String? {
        switch state {
        case .corrupt: String(localized: "Rebrab can’t read what it saved about the swap; \(keptWayOut)")
        case .newerVersion: String(localized: "a newer version of Rebrab saved the swap; \(keptWayOut)")
        case .absent, .loaded, .olderVersion: nil
        }
    }

    static var layoutUnreadReason: String {
        String(localized: "Rebrab can’t read the sections right now")
    }

    static var unsettledReason: String {
        String(localized: "the sections don’t show whether the last swap finished; \(keptWayOut)")
    }

    /// What ends a swap that trading back keeps whatever the retry: a layout that replaces every section, which ends the swap
    /// once it commits (MenuBarItemManager.commitProfileLayout, resetControllerAssignment). Restore Original Layout, Reset
    /// Settings and Rebuild trade back first, so they keep it too (wringer 01#3, G2).
    static var keptWayOut: String {
        String(localized: "to end it, apply a profile, restore a layout backup or use Reset Layout")
    }

    /// A trade back with no memory goes by the saved section record (unrecordedBase): one that can't be read is kept. The
    /// controller then holds it (#474), so a profile, a backup and Reset Layout are refused too: Set Aside is the way out.
    static var savedRecordUnreadReason: String {
        String(localized: "Rebrab can’t read the sections it saved; \(HeldLayoutText.tradeBackWayOut)")
    }

    static var unsavedReason: String {
        String(localized: "the traded-back sections weren’t saved")
    }

    static var laneReason: String {
        String(localized: "another layout change was running")
    }

    /// What a press says when the saved swap can't be settled: it was kept, and why.
    static func keptText(_ reason: String) -> String {
        String(localized: "Rebrab kept your swap as it is: \(reason).")
    }
}
