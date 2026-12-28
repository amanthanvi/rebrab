//
//  RebrabSectionController+Seams.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// The plan handed to the hiding backend, and the seams the section
/// controller answers without touching its record: the system's own overflow
/// and Per-app hiding state.
extension RebrabSectionController {
    func invalidateReplayPlan() {
        (hider as? MenuBarMechanism)?.invalidateLeftoverReplayPlan()
    }

    func reservePendingReplay() {
        (hider as? MenuBarMechanism)?.reservePendingLeftoverReplay { [weak self] in
            self?.currentPlan(ignoreClockBridge: true).hiddenApps ?? []
        }
    }

    func prepareReplayForApply() async {
        // A changed layout supersedes an old pass and should retry. A stop
        // cancels it. Only a request made after that stop may restart hiding.
        guard applyTickets.stopGeneration == hider.hidingStopGeneration else { return }
        reservePendingReplay()
        // Replay can recover the tracked grant that currently makes Per-app unavailable.
        if let mechanism = hider as? MenuBarMechanism, mechanism.lapsedGrants.contains(.tracked), let replay = mechanism.leftoverReplay.task {
            _ = await replay.value
        }
    }

    func finishUnavailableApply() {
        (hider as? MenuBarMechanism)?.dropTemporaryZenAssertion()
        (hider as? MenuBarMechanism)?.resumeReplayAfterApply()
        recordApplied(HidingPlan())
    }

    /// The plan for the current record, reveal and presents.
    func currentPlan(ignoreClockBridge: Bool = false) -> HidingPlan {
        // The temporary lift can expose locked items covered by the assertion.
        // Pending recovery must still respect every owner the ordinary plan hides.
        if !ignoreClockBridge, !hider.isPerApp, isClockBridgeShowingBar() {
            return appliedPlan.releasingForClock
        }
        let locked = context?.lockedSections ?? []
        // The lock's protection is the plan's last step (#108): room (RebrabSectionController+RevealRoom) only adds hiding.
        return protectingLockedOwners(plan(revealed: unlockedReveal, room: revealRoom()), locked: locked)
    }

    var presentingBundleIDs: Set<String> {
        Set(unlockedPresenting.compactMap { MenuBarItemTag.persistentIdentifierParts($0)?.namespace })
    }

    /// The concealed section of the hidden app identifier belongs to, or nil when its app is shown.
    func hiddenAppSection(of identifier: String) -> MenuBarSectionName? {
        guard let owner = MenuBarItemTag.persistentIdentifierParts(identifier)?.namespace,
              appliedPlan.hiddenApps.contains(owner)
        else { return nil }
        let sections = record.assignment.compactMap { key, section in
            MenuBarItemTag.persistentIdentifierParts(key)?.namespace == owner ? section : nil
        }
        return sections.contains(.hidden) ? .hidden : sections.first
    }

    // MARK: Ordering

    func ordered(_ items: [MenuBarItem], in section: MenuBarSectionName) -> [MenuBarItem] {
        guard items.count > 1 else { return items }
        let members = record.members(of: section)
        guard !members.isEmpty else { return items }
        let rank = Dictionary(members.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        // Resolve each identity once. The stable sort keeps duplicate identities
        // together and leaves unassigned items in their observed order at the end.
        let ranks = items.map { rank[$0.canonicalIdentifier] ?? Int.max }
        return items.indices.sorted { ranks[$0] < ranks[$1] }.map { items[$0] }
    }

    func displayOrdered(_ items: [MenuBarItem], in _: MenuBarSectionName) -> [MenuBarItem] {
        MenuBarItem.sortByLeadingEdge(items)
    }

    // MARK: Overflow

    @discardableResult
    func setOverflowHiddenIdentifiers(_ identifiers: Set<String>) -> Bool {
        let keys = Set(identifiers.map(SectionLayoutRecord.key))
        return installOverflow(AutomaticOverflow(selected: keys))
    }

    @discardableResult
    func setOverflowHiddenItems(_ items: [MenuBarItem]) -> Bool {
        setAutomaticOverflow(items, on: nil)
    }

    var overflowHiddenIdentifiers: Set<String> {
        automaticOverflow.selected
    }

    // MARK: Per-app hiding

    var appsHiddenBySystemSwitch: Set<String> {
        hider.isPerApp ? hider.perAppHidden : []
    }

    var appsWithoutSystemSwitch: Set<String> {
        hider.isPerApp ? hider.perAppUntracked : []
    }

    var appsChangedInSystemSettings: Set<String> {
        hider.isPerApp ? hider.perAppChangedExternally : []
    }

    func fileAccessDidChange() {
        refreshHidingAvailability()
        scheduleApply()
    }

    // MARK: Groups and self-writes

    func regatherGroups() { /* Groups follow their members' assignment; nothing drifts apart here. */ }

    func repairGroupInvariantIfNeeded() -> MenuBarItemGroupPolicy.CanonicalizationReport? {
        nil
    }

    func notePreferredPositionsSelfWrite() { /* Self-writes are told apart by the journal, not by time. */ }

    // MARK: Retained snapshots

    /// Keeps the latest drawn snapshot of every assigned item, so an item hidden
    /// at launch still has something to show in Layout, search and the Rebrab Bar. Runs at every application; a
    /// publication only fills the gap (`retainMissing`). The items come from the published
    /// list, so an ownerless snapshot (RebrabSectionController+Ownerless) is skipped: the snapshot it was made from stays.
    func retain(_ items: [MenuBarItem]) {
        var changed = false
        for item in items where Self.isRetainable(item) {
            let key = item.canonicalIdentifier
            guard record.assignment[key] != nil || retained[key] != nil else { continue }
            if retained[key]?.tag != item.tag || retained[key]?.title != item.title {
                changed = true
            }
            retained[key] = item
        }
        let stale = retained.keys.filter { record.assignment[$0] == nil }
        for key in stale {
            retained[key] = nil
            changed = true
        }
        // A carried entry (#460) goes as a snapshot would, judged by its key: unassigned, or taken over by this one's.
        let gone = prune.store.carried.keys.filter { record.assignment[$0] == nil || retained[$0] != nil }
        for key in gone {
            prune.store.carried[key] = nil
            changed = true
        }
        if changed { saveRetained() }
    }

    /// Retains the assigned items that have no snapshot yet, and changes no other. Runs at every publication
    /// (`cacheDidPublish`), which is far more often than an application: refreshing a snapshot there would save the
    /// store whenever a title changes, a clock's every minute.
    func retainMissing(_ items: [MenuBarItem]) {
        let missing = items.filter { Self.isRetainable($0) && retained[$0.canonicalIdentifier] == nil && record.assignment[$0.canonicalIdentifier] != nil }
        guard !missing.isEmpty else { return }
        for item in missing {
            retained[item.canonicalIdentifier] = item
            prune.store.carried[item.canonicalIdentifier] = nil
        }
        saveRetained()
    }

    /// Whether item can be retained: drawn with a width, not a control item, and not an ownerless snapshot.
    nonisolated static func isRetainable(_ item: MenuBarItem) -> Bool {
        !item.isControlItem && item.bounds.width > 0 && !isOwnerless(item)
    }

    /// The assignments a section move takes with it (SectionLayoutRecord.strandedKeys).
    func stranded(movingWith identifiers: [String], to section: MenuBarSectionName) -> [String] {
        let live = context?.liveItems ?? []
        let listed = MenuBarItemAXProvider.listedOnly(in: live)
        let stranded = record.strandedKeys(
            movingWith: identifiers,
            to: section,
            live: live.map(\.uniqueIdentifier),
            listedOverflowed: listed.listed.subtracting(listed.switchedOff),
            own: ownBundleIDs
        )
        // One switch can move between hosts. Include its old aliases in the same
        // authorization and commit, never an unrelated switch on a shared host.
        let switches = Set(identifiers.compactMap(AppleMenuItems.identify))
        let moving = Set(identifiers.map(SectionLayoutRecord.key))
        var additional = Set(stranded.filter { AppleMenuItems.identify($0) == nil })
        for (key, current) in record.assignment where current != section && !moving.contains(key) {
            if let item = AppleMenuItems.identify(key), switches.contains(item) { additional.insert(key) }
        }
        return additional.sorted()
    }
}
