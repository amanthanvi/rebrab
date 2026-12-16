//
//  RebrabSectionController+Zen.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarControl
import MenuBarModel

/// Extra concealment lasts only as long as Zen. It never assigns a section, changes the order table
/// or turns off a switch in System Settings. The retained tiles live only in this controller.
struct ZenConcealment {
    var keepsClockAndControlCenter: Bool
    var clearingPerApp = false
    private(set) var items: [MenuBarItem] = []
    private var known: Set<String> = []

    init(keepsClockAndControlCenter: Bool) {
        self.keepsClockAndControlCenter = keepsClockAndControlCenter
    }

    /// A new app can arrive mid-session. Repeated publications of the same tile, including the
    /// snapshots we put back into the list, must not schedule another apply.
    mutating func remember(_ candidates: [MenuBarItem], own: Set<String>) -> Bool {
        let before = items.count
        for item in candidates where RebrabSectionController.isRetainable(item) {
            let key = item.canonicalIdentifier
            guard !known.contains(key), Self.mayHide(key, own: own, keepingControls: false) else { continue }
            known.insert(key)
            items.append(item)
        }
        return items.count != before
    }

    /// Never opt a whole Apple host into hiding. Standard has a fixed list of independently
    /// addressable system items. Unknown titles, including privacy indicators, are left alone.
    static func mayHide(_ key: String, own: Set<String>, keepingControls: Bool) -> Bool {
        guard let (owner, title) = MenuBarItemTag.persistentIdentifierParts(key),
              !owner.isEmpty, owner != "null", !own.contains(owner) else { return false }
        if owner == SharedConstants.menuBarHostingBundleID {
            guard let item = MenuBarMechanism.systemItem(forTitle: title) else { return false }
            return !keepingControls || (item != .clock && item != .controlCenter)
        }
        guard owner.hasPrefix("com.apple.") else { return true }
        return !AppleMenuItems.isSharedHost(owner) && AppleMenuItems.identify(key) != nil
    }
}

extension RebrabSectionController {
    var zenRequested: Bool { roomState.zen != nil }

    /// Both checks matter during a method change. The plan must never translate the request into
    /// a persistent Per-app operation, even while the previous method is still in force.
    var concealsVisibleForZen: Bool {
        guard let zen = roomState.zen, recordHold == nil, isHidingAvailable,
              hider.isPerApp == gates(on: nil).perAppChosen else { return false }
        return !hider.isPerApp || zen.clearingPerApp
    }

    func setZenConcealment(_ active: Bool, keepingControls: Bool = false, clearingPerApp: Bool = false) {
        if active {
            guard roomState.zen?.keepsClockAndControlCenter != keepingControls ||
                roomState.zen?.clearingPerApp != clearingPerApp else { return }
            if !zenRequested {
                roomState.zen = ZenConcealment(keepsClockAndControlCenter: keepingControls)
                endPresentationsForModeChange()
            }
            roomState.zen?.keepsClockAndControlCenter = keepingControls
            roomState.zen?.clearingPerApp = clearingPerApp
            let live = context?.liveItems ?? []
            _ = roomState.zen?.remember(live, own: ownBundleIDs)
        } else {
            guard zenRequested else { return }
            roomState.zen = nil
        }
        if !active || !clearingPerApp { (hider as? MenuBarMechanism)?.dropTemporaryZenAssertion(invalidate: true) }
        listing.changes.send()
        scheduleRoomReplan()
    }

    func rememberZenItems(_ items: [MenuBarItem]) {
        guard concealsVisibleForZen, roomState.zen?.remember(items, own: ownBundleIDs) == true else { return }
        scheduleRoomReplan()
    }

    /// An unassigned sibling of a hidden app follows that app. It must not become a Visible
    /// listing or count as a Visible vote when a section is deliberately revealed.
    private func zenVisibleItems(_ zen: ZenConcealment) -> [MenuBarItem] {
        var hiddenOwners = Set<String>(), shownOwners = Set<String>()
        for (key, section) in record.assignment {
            guard let owner = RevealLockOwners.owner(of: key) else { continue }
            if section == .visible { shownOwners.insert(owner) } else { hiddenOwners.insert(owner) }
        }
        return zen.items.filter { item in
            let key = item.canonicalIdentifier
            if let assigned = record.assignment[key] { return assigned == .visible }
            guard let owner = RevealLockOwners.owner(of: key) else { return false }
            return owner == SharedConstants.menuBarHostingBundleID || shownOwners.contains(owner) || !hiddenOwners.contains(owner)
        }
    }

    var zenSnapshots: [MenuBarItem] {
        guard let zen = roomState.zen, concealsVisibleForZen else { return [] }
        return zenVisibleItems(zen).filter { appliedPlan.madeRoom.contains($0.canonicalIdentifier) }
    }

    /// Compute a separate Standard request on a copy. A new Visible item must never
    /// become a vote in the saved Per-app policy, even when it has a Hidden sibling.
    func perAppZenRoom(
        in base: [String: MenuBarSectionName], revealed: MenuBarSectionName?, switchedOff: Set<String>
    ) -> Set<String> {
        guard hider.isPerApp, concealsVisibleForZen else { return [] }
        var copy = base
        let temporary = zenRoom(in: &copy, switchedOff: switchedOff)
        guard !temporary.isEmpty else { return [] }
        return HidingPlan.make(
            assignment: copy,
            revealed: revealed,
            presenting: presentingBundleIDs,
            presentingIdentifiers: unlockedPresenting,
            ownBundleIDs: ownBundleIDs,
            overflow: temporary
        ).madeRoom
    }

    func zenRoom(in assignment: inout [String: MenuBarSectionName], switchedOff: Set<String>) -> Set<String> {
        guard let zen = roomState.zen, concealsVisibleForZen else { return [] }
        for item in zenVisibleItems(zen) { assignment[item.canonicalIdentifier] = .visible }
        return Set(assignment.compactMap { key, section in
            guard section == .visible, !switchedOff.contains(key),
                  ZenConcealment.mayHide(key, own: ownBundleIDs, keepingControls: zen.keepsClockAndControlCenter)
            else { return nil }
            return key
        })
    }
}
