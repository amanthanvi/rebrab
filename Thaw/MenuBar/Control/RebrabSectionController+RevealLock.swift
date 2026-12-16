//
//  RebrabSectionController+RevealLock.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// The reveal lock in the plan (MB-SEC-056). The lock's own check is at each reveal; this keeps a reveal that missed
/// it and per-app hiding from showing a locked section's items. The Clock bridge is the one exception (currentPlan()).
extension RebrabSectionController {
    /// The revealed section, unless the reveal lock covers a section it would show.
    var unlockedReveal: MenuBarSectionName? {
        guard let revealedSection, let locked = context?.lockedSections, !locked.isEmpty else { return revealedSection }
        return RevealGate.sectionsShown(revealing: revealedSection).contains(where: locked.contains) ? nil : revealedSection
    }

    /// The items presented one at a time, less those that need a grant of their own and have none: an item behind a
    /// lock, or one whose app has an item behind one, which per-app hiding would show with it (council round 3,
    /// finding 1). The same check as the gate's needsItemGrant; this set is the plan's and the backend's presenting.
    /// A capture lease (#499) counts as such a grant for the keys of its batch.
    var unlockedPresenting: Set<String> {
        guard let context, case let locked = context.lockedSections, !locked.isEmpty else { return presenting }
        return presenting.filter { key in
            context.isOpenedItem(key) || context.isCaptureLeased(key) || !RevealLockOwners.needsGrant(key, in: record.assignment, locked: locked)
        }
    }

    /// Hiding is per app, so an app with an item behind a lock stays hidden, unless it has an item assigned to Visible.
    /// The lock only ever adds hiding (council round 2, finding 1): an app the plan hides stays hidden, and owners are
    /// read from the record's assignments, never from what the last plan did.
    func protectingLockedOwners(_ plan: HidingPlan, locked: Set<MenuBarSectionName>) -> HidingPlan {
        var plan = plan
        guard let context else { return plan }
        let configured = context.configuredRevealLocks
        if !configured.isEmpty {
            // A temporary grant never grants permanent recovery upon opt-out.
            var held = AppleItemPlan()
            plan.configuredAppleLocks = held.protect(assignment: record.assignment, locked: configured, opened: [])
            if hider.isPerApp, !AppleMenuItems.hasConsent {
                plan.protectedAppleItems.formUnion(plan.configuredAppleLocks)
            }
        }
        guard !locked.isEmpty else { return plan }
        // Only what is presented now counts as opened, so a finished open can't exempt its app for the rest of the grant.
        let opened = Set(presenting.filter { context.isOpenedItem($0) || context.isCaptureLeased($0) })
        let owners = RevealLockOwners(sections: record.assignment, locked: locked, opened: opened, own: ownBundleIDs)
        var apple = plan.appleItems
        let protected = apple.protect(assignment: record.assignment, locked: locked, opened: opened)
        plan.protectedAppleItems.formUnion(protected)
        if hider.isPerApp || plan.standardAppleItems {
            if !hider.isPerApp { apple = apple.restricted(to: AppleMenuItems.standardSwitches) }
            apple.observed.formUnion(observedAppleSwitches.intersection(protected))
            plan.appleItems = apple
            plan.concealedIdentifiers.formUnion(apple.concealed)
        }
        for owner in owners.protected where !AppleMenuItems.isSharedHost(owner) {
            if hider.isPerApp, AppleMenuItems.isSwitchHost(owner) { continue }
            if plan.standardAppleItems, owner == "com.apple.Siri" || owner == "com.apple.weather.menu" { continue }
            plan.hiddenApps.insert(owner)
            plan.shownApps.remove(owner)
            plan.splitApps.remove(owner)
            plan.concealedIdentifiers.formUnion(record.assignment.compactMap { key, section in
                section != .visible && RevealLockOwners.owner(of: key) == owner ? key : nil
            })
        }
        return plan
    }
}

/// Which apps the reveal lock hides whole, and which it can't protect, from each item's section.
nonisolated struct RevealLockOwners: Equatable {
    /// Apps with an item in a locked section and none in Visible: hidden whole.
    var protected: Set<String> = []
    /// Apps with an item in a locked section and one assigned to Visible: per-app hiding can't keep the locked one off
    /// the bar. Listed in Settings; the plan never shows them for it.
    var unprotectable: Set<String> = []

    /// opened is the keys opened on their own after asking: hiding is per app, so their app shows, other items and all.
    init(sections: [String: MenuBarSectionName], locked: Set<MenuBarSectionName>, opened: Set<String>, own: Set<String>) {
        var lockedOwners = Set<String>()
        var visibleOwners = Set<String>()
        // Outside the loop, so an opened unassigned item counts for its app too.
        let openedOwners = Set(opened.compactMap(Self.owner(of:)))
        for (key, section) in sections {
            guard let owner = Self.owner(of: key), owner != SharedConstants.menuBarHostingBundleID, !own.contains(owner) else { continue }
            if locked.contains(section) { lockedOwners.insert(owner) }
            if section == .visible { visibleOwners.insert(owner) }
        }
        protected = lockedOwners.subtracting(visibleOwners).subtracting(openedOwners)
        unprotectable = lockedOwners.intersection(visibleOwners)
    }

    /// The sections that put a key behind the lock: its assigned section, or, unassigned, every section its app has an
    /// assigned key in. An unassigned key never counts as Visible.
    static func lockSections(of key: String, in assignment: [String: MenuBarSectionName]) -> Set<MenuBarSectionName> {
        if let item = AppleMenuItems.identify(key), assignment[key] != .visible {
            let aliases = AppleMenuItems.sections(of: item, in: assignment)
            if !aliases.isEmpty { return aliases }
        }
        if let assigned = assignment[key] { return [assigned] }
        guard let owner = owner(of: key) else { return [] }
        return Set(assignment.compactMap { owner == Self.owner(of: $0.key) ? $0.value : nil })
    }

    /// The subset of `locked` sections that actually cover `key` under the same rule as `needsGrant`:
    /// `key`'s own assigned section(s), plus any sibling section in `locked` only when `key`'s app
    /// has no item assigned to `.visible`.
    static func coveringLockSections(
        of key: String,
        in assignment: [String: MenuBarSectionName],
        locked: Set<MenuBarSectionName>
    ) -> Set<MenuBarSectionName> {
        guard !locked.isEmpty else { return [] }
        var covered = lockSections(of: key, in: assignment).intersection(locked)
        if let owner = owner(of: key) {
            let ownerSections = assignment.compactMap { owner == Self.owner(of: $0.key) ? $0.value : nil }
            if !ownerSections.contains(.visible) {
                covered.formUnion(ownerSections.filter(locked.contains))
            }
        }
        return covered
    }

    /// Whether a key needs a grant of its own to show: it's behind a lock by its assignment, or its app has an item
    /// behind one and no item assigned to Visible (an app with one is on the bar anyway).
    static func needsGrant(_ key: String, in assignment: [String: MenuBarSectionName], locked: Set<MenuBarSectionName>) -> Bool {
        !coveringLockSections(of: key, in: assignment, locked: locked).isEmpty
    }

    /// The owner bundle of a persisted identifier, or nil for the null namespace.
    static func owner(of key: String) -> String? {
        guard let namespace = MenuBarItemTag.persistentIdentifierParts(key)?.namespace, namespace != "null" else { return nil }
        return namespace
    }
}
