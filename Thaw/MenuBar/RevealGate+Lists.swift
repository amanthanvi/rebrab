//
//  RevealGate+Lists.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// What lists leave out while a section is locked (MB-SEC-056). Moves read the full inventory themselves.
extension RevealGate {
    /// The layout record the lock reads: the live controller's, or the saved one in a process without it (the settings
    /// process). Observes ``layoutRevision`` so views screening against assignments redraw on membership commits.
    /// The record's assignments, for the plan's own rules.
    var layoutAssignment: [String: MenuBarSectionName]? {
        layoutRecord?.assignment
    }

    private var layoutRecord: SectionLayoutRecord? {
        if case let .record(record, _) = lockRecord { return record }
        return nil
    }

    /// The record lists screen by, and whether the saved one is held (#474): the running controller's, or the saved one
    /// in a process without a controller (the settings process), which can't say where anything is when it can't be read.
    private enum LockRecord {
        case record(SectionLayoutRecord, held: Bool)
        case none
        case heldUnread
    }

    private var lockRecord: LockRecord {
        _ = layoutRevision
        if let controller = menuBarManager?.sectionController as? RebrabSectionController {
            return .record(controller.record, held: controller.recordHold != nil)
        }
        let saved = SectionLayoutRecord.loadState(from: settings.defaults)
        if saved.isHeld { return .heldUnread }
        return saved.record.map { .record($0, held: false) } ?? .none
    }

    /// The record's assignment while it is read and not held (#474); nil while it is held, unread or missing. A capture
    /// lease covers nothing without it (#499).
    var unheldAssignment: [String: MenuBarSectionName]? {
        if case let .record(record, held: false) = lockRecord { return record.assignment }
        return nil
    }

    /// The sections that put an item behind the lock, by its assignment: its own section, or, when it has none, every
    /// section its app has an assigned item in. The same rule as the plan's (council round 2, finding 1), so a list
    /// screens what the bar hides, whatever bucket the item is drawn in (Always Hidden switched off, say).
    ///
    /// Fails closed while the saved record is held (#474), for lists and screening only: with no controller every item is
    /// behind every lock, and in the app an item the record made from the saved order doesn't assign is too.
    func lockSections(of identifier: String) -> Set<MenuBarSectionName> {
        let lockable = Set([MenuBarSectionName.hidden, .alwaysHidden].filter(settings.locks))
        switch lockRecord {
        case .heldUnread:
            return lockable
        case .none:
            return []
        case let .record(record, held):
            let key = SectionLayoutRecord.key(identifier)
            if held, record.assignment[key] == nil { return lockable }
            return RevealLockOwners.lockSections(of: key, in: record.assignment)
        }
    }

    /// The apps with an item in a section a lock is on for and an item assigned to Visible: per-app hiding can't keep
    /// their locked items off the bar.
    func unprotectableApps() -> Set<String> {
        let lockable = Set([MenuBarSectionName.hidden, .alwaysHidden].filter(settings.locks))
        guard !lockable.isEmpty, let record = layoutRecord else { return [] }
        return RevealLockOwners(sections: record.assignment, locked: lockable, opened: [], own: [ThawMenuBarIdentity.bundleIdentifier]).unprotectable
    }

    /// Whether a list or notice leaves the item out: it's behind a lock now, saved IDs included.
    func isScreened(_ identifier: String) -> Bool {
        let locked = lockedSections
        return !locked.isEmpty && !lockSections(of: identifier).isDisjoint(with: locked)
    }

    /// Whether the item is behind a lock that's on, whatever grant has opened it: what a card the system keeps after
    /// the grant ends leaves out (the Hidden items snippet, 04#1.3).
    func isConfiguredLocked(_ identifier: String) -> Bool {
        lockSections(of: identifier).contains(where: settings.locks)
    }

    /// The items not behind a lock now.
    func unlockedItems(_ items: [MenuBarItem]) -> [MenuBarItem] {
        guard !lockedSections.isEmpty else { return items }
        return items.filter { !isScreened($0.uniqueIdentifier) }
    }

    /// The cache with each item behind a lock taken out, from whichever bucket it is in.
    func screened(_ cache: MenuBarItemCache) -> MenuBarItemCache {
        guard !lockedSections.isEmpty else { return cache }
        var screened = cache
        for section in MenuBarSectionName.allCases {
            screened[section] = cache[section].filter { !isScreened($0.uniqueIdentifier) }
        }
        return screened
    }

    // MARK: Link routes

    #if DEBUG
    /// Test-only compatibility shim matching the pre-grant-ID proxy-press lock admission helper.
    func admitsPress(
        of candidates: [String],
        bundle: String,
        deputy: DeputyAdmission? = nil
    ) async -> Bool {
        guard deputy?.isStillValid() != false, !isTerminating else { return false }
        guard !lockedSections.isEmpty else { return true }
        let appLocked = bundleHasLockedItem(bundle) || candidates.contains(where: needsItemGrant)
        guard appLocked else { return !candidates.isEmpty }
        guard candidates.count == 1,
              await unlockingItem(candidates[0], origin: .request, deputy: deputy)
        else { return false }
        return deputy?.isStillValid() != false && !candidates.contains(where: needsItemGrant)
    }
    #endif

    /// Whether any of bundle's assigned items is behind a lock now, and none is assigned to Visible (an app with one is on
    /// the bar anyway).
    func bundleHasLockedItem(_ bundle: String) -> Bool {
        let locked = lockedSections
        guard !locked.isEmpty, let record = layoutRecord else { return false }
        return record.assignment.contains { RevealLockOwners.owner(of: $0.key) == bundle && locked.contains($0.value) }
            && !record.assignment.contains { RevealLockOwners.owner(of: $0.key) == bundle && $0.value == .visible }
    }

    /// The locked sections a move of these items would take something out of: their own and, for their apps' stranded
    /// keys and absent siblings, their apps' assigned sections.
    func lockedSources(ofMoving itemIDs: [String]) -> [MenuBarSectionName] {
        Array(Set(itemIDs.flatMap(lockSections(of:))).filter(isLocked))
    }

    /// Whether any of owner's assigned items is behind a lock now (including mixed apps, so notices never leak the app
    /// name of a locked item).
    func hasLockedItem(forOwner ownerID: String) -> Bool {
        let locked = lockedSections
        guard !locked.isEmpty, let assignment = layoutAssignment else { return false }
        return assignment.contains { RevealLockOwners.owner(of: $0.key) == ownerID && locked.contains($0.value) }
    }

    /// Screens a refusal that names something at announcement and render time when its item, app or group's member is
    /// behind a lock now, so a notice still up after a relock names nothing it covers (01#8, 2.7).
    func screenedRefusal(_ refusal: LayoutBarFeedbackCenter.Refusal) -> LayoutBarFeedbackCenter.Refusal {
        guard let target = refusal.screenTarget else { return refusal }
        let locked = lockedSections
        guard !locked.isEmpty else { return refusal }
        if target.itemIdentifiers.contains(where: isScreened)
            || target.ownerIdentifiers.contains(where: hasLockedItem(forOwner:))
        {
            return refusal.screened(by: target)
        }
        if target.failClosedWhenOwnerUnresolved {
            let knownOwners = Set((layoutAssignment ?? [:]).keys.map(RevealLockOwners.owner(of:)))
            let resolvedKnownOwner = target.ownerIdentifiers.contains { knownOwners.contains($0) }
            if !resolvedKnownOwner {
                return refusal.screened(by: target)
            }
        }
        return refusal
    }

    /// Synchronous swap authorization when Hidden needs no prompt: either Hidden has no configured lock,
    /// or Hidden has an active global section grant. Presentation grants, which live apart, never qualify (06#8).
    func immediateSwapAuthorization() -> SwapAuthorization? {
        guard settings.locks(.hidden) else {
            return .whileUnlocked(
                gateID: ObjectIdentifier(self),
                epoch: settings.epoch,
                securityGeneration: securityGeneration,
                grantID: nil,
                grantDeadline: nil,
                mintedRelockRevision: swapRelockRevision
            )
        }
        guard let liveGrant = sectionGrants[.hidden], isCurrent(liveGrant) else {
            return nil
        }
        return .whileUnlocked(
            gateID: ObjectIdentifier(self),
            epoch: liveGrant.epoch,
            securityGeneration: securityGeneration,
            grantID: liveGrant.id,
            grantDeadline: liveGrant.deadline,
            mintedRelockRevision: swapRelockRevision
        )
    }

    /// Authorizes one swap or swap-back operation without creating or modifying global section grants.
    /// Returns a per-operation token captured by value in ``SwapEnvironment``.
    func authorizeSwap() async -> SwapAuthorization? {
        if let immediate = immediateSwapAuthorization() {
            return immediate
        }
        let askedGeneration = securityGeneration
        let askedEpoch = settings.epoch
        // As unlock() does: an answer that arrives after Zen Mode started authorizes no swap (MB-REV-016).
        let askedZen = zenStarts
        guard await authorize(.reveal) == .granted,
              securityGeneration == askedGeneration,
              settings.epoch == askedEpoch,
              zenStarts == askedZen
        else { return nil }
        return .authenticated(
            gateID: ObjectIdentifier(self),
            epoch: askedEpoch,
            securityGeneration: askedGeneration,
            deadline: clocks.uptime() + Self.longestUnlock
        )
    }

    /// Runs this swap operation's own `hide` step inside `prepare()` with an explicit one-shot attribution token.
    /// If `authorization` was a currently valid `.whileUnlocked` token bound to a live global Hidden grant and
    /// `hide(token)` itself ended that exact grant via attributed benign relock (with no grant minted, no hard
    /// relock, no nested consume, and no unattributed relock or item-grant change), transitions the token to
    /// `.consumedByOwnHide` bound to the original epoch, `securityGeneration`, grant ID, deadline, and post-hide
    /// `swapRelockRevision`.
    func consumeSwapGrantDuringOwnHide(
        _ authorization: SwapAuthorization,
        hide: (OwnSwapHideToken?) -> Void
    ) -> SwapAuthorization {
        guard case let .whileUnlocked(gateID, epoch, generation, grantID?, grantDeadline?, mintedRevision) = authorization,
              allowsSwapCommit(authorization),
              sectionGrants[.hidden]?.id == grantID
        else {
            hide(nil)
            return authorization
        }
        let generationBefore = securityGeneration
        let grantIssuesBefore = swapGrantIssueCount
        let ownHideClean = runOwnSwapHideWindow { token in
            hide(token)
        }
        guard ownHideClean,
              sectionGrants[.hidden] == nil,
              securityGeneration == generationBefore,
              swapGrantIssueCount == grantIssuesBefore,
              swapRelockRevision > mintedRevision
        else {
            return authorization
        }
        return .consumedByOwnHide(
            gateID: gateID,
            epoch: epoch,
            securityGeneration: generation,
            grantID: grantID,
            deadline: grantDeadline,
            relockRevisionAfterHide: swapRelockRevision
        )
    }

    /// Right before a swap or swap back prepares or commits: checks that this operation's own
    /// authorization is still valid on this gate.
    func allowsSwapCommit(_ authorization: SwapAuthorization) -> Bool {
        guard !Task.isCancelled, authorization.gateID == ObjectIdentifier(self) else {
            return false
        }
        guard settings.locks(.hidden) else { return true }
        switch authorization {
        case let .whileUnlocked(_, epoch, generation, grantID, grantDeadline, mintedRevision):
            guard epoch == settings.epoch,
                  securityGeneration == generation,
                  swapRelockRevision == mintedRevision,
                  let grantID,
                  let grantDeadline,
                  let liveGrant = sectionGrants[.hidden],
                  isCurrent(liveGrant),
                  liveGrant.id == grantID
            else { return false }
            return clocks.uptime() < grantDeadline && liveGrant.deadline == grantDeadline
        case let .consumedByOwnHide(_, epoch, generation, _, deadline, expectedRevision):
            return epoch == settings.epoch
                && securityGeneration == generation
                && clocks.uptime() < deadline
                && sectionGrants[.hidden] == nil
                && swapRelockRevision == expectedRevision
        case let .authenticated(_, epoch, generation, deadline):
            return epoch == settings.epoch
                && securityGeneration == generation
                && clocks.uptime() < deadline
        }
    }
}
