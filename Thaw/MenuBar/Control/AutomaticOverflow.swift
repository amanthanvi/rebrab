//
//  AutomaticOverflow.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel

/// Temporary room belongs to a single bar. Standard's allow list is global, so
/// with multiple displays only macOS folds items automatically. Each display
/// still lists its own folds, and a user can ask to open one.
struct AutomaticOverflow {
    var display: CGDirectDisplayID?
    var selected: Set<String> = []
    var snapshots: [MenuBarItem] = []

    func identifiers(on displayID: CGDirectDisplayID?) -> Set<String> {
        guard let display, display == displayID else { return [] }
        return selected
    }

    /// Hiding one item must never take another of the same app with it,
    /// including a sibling the walk missed but the record knows about.
    nonisolated static func canConceal(_ key: String, among known: Set<String>, own: Set<String>) -> Bool {
        guard let owner = MenuBarItemTag.persistentIdentifierParts(key)?.namespace,
              owner != "null", !owner.isEmpty, !own.contains(owner),
              owner != SharedConstants.menuBarHostingBundleID, !owner.hasPrefix("com.apple.")
        else { return false }
        return !known.contains { $0 != key && MenuBarItemTag.persistentIdentifierParts($0)?.namespace == owner }
    }
}

extension RebrabSectionController {
    var overflowHidden: Set<String> {
        automaticOverflow.selected
    }

    @discardableResult
    func setAutomaticOverflow(_ items: [MenuBarItem], on display: CGDirectDisplayID?) -> Bool {
        let keys = Set(items.map(\.canonicalIdentifier))
        return installOverflow(AutomaticOverflow(display: display, selected: keys, snapshots: items))
    }

    @discardableResult
    func installOverflow(_ next: AutomaticOverflow) -> Bool {
        let changed = next.selected != overflowHidden || (!next.selected.isEmpty && next.display != automaticOverflow.display)
        automaticOverflow = next
        guard changed else { return false }
        listing.changes.send()
        scheduleRoomReplan()
        return true
    }

    /// The app's press owns this room with the same token as the presentation.
    /// The last owner releasing it is what puts the original items back.
    func reserveOverflowRoom(_ items: [MenuBarItem], for key: String, token: UInt64) {
        guard let index = activeTemporaryReveals[key]?.firstIndex(where: { $0.token == token }) else { return }
        activeTemporaryReveals[key]?[index].overflowRoom = items
        scheduleRoomReplan()
    }

    /// Both kinds of room retain snapshots in memory only, including new items
    /// that have no assignment yet. They keep their place in Visible.
    var overflowSnapshots: [MenuBarItem] {
        automaticOverflow.snapshots + activeTemporaryReveals.values.flatMap { $0.flatMap(\.overflowRoom) }
    }

    var hasOverflowRoom: Bool {
        !overflowHidden.isEmpty || activeTemporaryReveals.values.contains { entries in
            entries.contains { !$0.overflowRoom.isEmpty }
        }
    }

    func resetOverflowRoom() {
        guard hasOverflowRoom else { return }
        automaticOverflow = AutomaticOverflow()
        clearPresentationRoom()
        listing.changes.send()
        scheduleRoomReplan()
    }

    func clearPresentationRoom() {
        for key in Array(activeTemporaryReveals.keys) {
            guard var entries = activeTemporaryReveals[key] else { continue }
            for index in entries.indices { entries[index].overflowRoom = [] }
            activeTemporaryReveals[key] = entries
        }
    }

    /// Recheck the mode and membership at activation. In particular, a switch
    /// to Per-app must never turn a temporary shortage into a persistent write.
    func overflowRoom(in assignment: inout [String: MenuBarSectionName], revealed: MenuBarSectionName?) -> Set<String> {
        guard hasOverflowRoom, !roomHeldOffForDrag, recordHold == nil, !hider.isPerApp, isHidingAvailable else { return [] }
        let gates = gates(on: automaticOverflow.display)
        guard !gates.perAppChosen, !gates.dragging else { return [] }
        var extra = Set<String>()
        if revealed == nil, !gates.hiddenAlwaysShown, !gates.hiddenHeld {
            extra = overflowHidden
        }
        for key in unlockedPresenting {
            for entry in activeTemporaryReveals[key] ?? [] {
                extra.formUnion(entry.overflowRoom.map(\.canonicalIdentifier))
            }
        }
        guard !extra.isEmpty else { return [] }
        let known = Set(assignment.keys).union((context?.liveItems ?? []).map(\.canonicalIdentifier))
        let safe = extra.filter { key in
            (assignment[key] ?? .visible) == .visible && AutomaticOverflow.canConceal(key, among: known, own: ownBundleIDs)
        }
        for key in safe { assignment[key] = .visible }
        return safe
    }
}
