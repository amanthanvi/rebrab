//
//  RevealGate+PressAuthorization.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// Grant-bound authorization tokens and synchronized commit-gate mirroring for in-flight
/// presses and synthetic clicks (MB-SEC-056, #399).
extension RevealGate {
    /// Copies current reveal-lock switches, grants, assignment, and lifecycle flags into `commitGate`.
    func syncCommitState() {
        let switches = Set([MenuBarSectionName.hidden, .alwaysHidden].filter(settings.locks))
        let secGrants = sectionGrants.mapValues {
            PressCommitGrant(id: $0.id, epoch: $0.epoch, deadline: $0.deadline)
        }
        let perItemGrants = itemGrants.mapValues { grants in
            grants.map { PressCommitGrant(id: $0.id, epoch: $0.epoch, deadline: $0.deadline) }
        }
        let snapshot = PressCommitSnapshot(
            securityGeneration: securityGeneration,
            zenStarts: zenStarts,
            settingsEpoch: settings.epoch,
            lockSwitches: switches,
            sectionGrants: secGrants,
            itemGrants: perItemGrants,
            assignment: layoutAssignment ?? [:],
            isTerminating: isTerminating
        )
        commitGate.replace(with: snapshot)
    }

    /// Refreshes the assignment map in `commitGate` after a section commit without altering grants.
    func syncLayoutAssignment() {
        let current = layoutAssignment ?? [:]
        commitGate.update { $0.assignment = current }
    }

    /// Zen Mode started: revokes every active reveal grant at once and invalidates
    /// concealed presses admitted before Zen started.
    func noteZenStarted() {
        zenStarts += 1
        clearAllGrants()
        syncCommitState()
        onRevocation?()
    }

    /// Termination has begun: refuse queued presses and synthetic clicks during the shutdown window
    /// without hiding items.
    func markTerminating() {
        guard !isTerminating else { return }
        isTerminating = true
        syncCommitState()
    }

    /// Whether a reveal of section may go ahead now. A request to a locked section asks, and runs retry once the
    /// person unlocks it (retry checks again); any other origin is refused without asking.
    /// When `onOutcome` is given, it fires once after an asynchronous check finishes (`true` after `retry`, `false` if denied).
    func admits(
        revealing section: MenuBarSectionName,
        origin: RevealOrigin,
        onOutcome: (@MainActor (Bool) -> Void)? = nil,
        retry: @escaping @MainActor () -> Void
    ) -> Bool {
        guard !lockedSections(revealing: section).isEmpty else { return true }
        if origin == .request {
            let sections = needed(Self.sectionsShown(revealing: section))
            Task {
                let unlocked = await unlock(sections)
                if unlocked { retry() }
                onOutcome?(unlocked)
            }
        } else {
            onOutcome?(false)
        }
        return false
    }

    /// Asks once for sections, if any is locked and origin is a request, and answers whether all are unlocked after.
    func unlocking(_ sections: [MenuBarSectionName], origin: RevealOrigin) async -> Bool {
        guard sections.contains(where: isLocked) else { return true }
        guard origin == .request else { return false }
        return await unlock(needed(sections))
    }

    /// Whether opening the item needs a grant of its own: it's behind a lock, or its app has an item behind one, so
    /// per-app hiding keeps it off the bar until it's opened on its own.
    func needsItemGrant(_ identifier: String) -> Bool {
        let locked = lockedSections
        let key = SectionLayoutRecord.key(identifier)
        guard !locked.isEmpty, !isOpenedItem(key), let assignment = layoutAssignment else { return false }
        return RevealLockOwners.needsGrant(key, in: assignment, locked: locked)
    }

    #if DEBUG
    /// Test-only compatibility shim matching the pre-grant-ID item unlock API.
    func unlockingItem(
        _ identifier: String,
        origin: RevealOrigin,
        deputy: DeputyAdmission? = nil
    ) async -> Bool {
        guard deputy?.isStillValid() != false, !isTerminating else { return false }
        guard needsItemGrant(identifier) else { return true }
        guard origin == .request else { return false }
        let asked = securityGeneration, zen = zenStarts
        let result = await authorizeResult(.reveal)
        guard result.outcome == .granted,
              securityGeneration == asked,
              zenStarts == zen,
              deputy?.isStillValid() != false,
              !isTerminating
        else { return false }
        _ = giveReturningID(
            item: SectionLayoutRecord.key(identifier),
            authenticatedAt: result.authenticatedAt,
            isAuthenticated: true
        )
        return true
    }

    /// Test-only compatibility shim for a presentation-closing open capped at its covering grant's deadline.
    func noteOpening(_ identifier: String) {
        guard isAnyLockOn, !needsItemGrant(identifier) else { return }
        let key = SectionLayoutRecord.key(identifier)
        guard let deadline = coveringGrantDeadline(forKey: key) else { return }
        _ = giveReturningID(item: key, maxDeadline: deadline, isAuthenticated: false)
    }
    #endif

    /// Whether turning a lock off may go ahead: it asks when macOS can ask, and needs nothing when it can't, since
    /// nothing could check it then and the items would otherwise stay locked away.
    func mayTurnOff() async -> Bool {
        guard evaluator.canAuthenticate() else { return true }
        let asked = securityGeneration
        let outcome = await authorize(.turnOff)
        return securityGeneration == asked && (outcome == .unavailable || outcome == .granted)
    }

    /// Asks the one dialog and returns its absolute monotonic deadline and revocation identity,
    /// granting nothing in the app: the settings process's previews share the exact deadline of
    /// any coalesced app grant and refuse replies spanning a relock, lock-on, or Zen start (MB-REV-016).
    func confirmUnlockDetails() async -> UnlockConfirmation {
        let askedGeneration = securityGeneration
        let askedZen = zenStarts
        let askedEpoch = settings.epoch
        let result = await authorizeResult(.reveal)
        guard result.outcome == .granted,
              let authenticatedAt = result.authenticatedAt,
              securityGeneration == askedGeneration,
              zenStarts == askedZen,
              settings.epoch == askedEpoch
        else {
            return .denied
        }
        return UnlockConfirmation(
            granted: true,
            deadline: authenticatedAt + Self.longestUnlock,
            lockEpoch: askedEpoch
        )
    }

    /// Asks the one dialog, granting nothing: the settings process's previews unlock after the app confirms.
    /// An answer after a real relock, or after Zen Mode started, confirms nothing (MB-REV-016).
    func confirmsUnlock() async -> Bool {
        await confirmUnlockDetails().granted
    }

    /// Result of capturing authorization when clicking a tile in a presentation (such as the Rebrab Bar)
    /// right before closing that presentation.
    enum PresentationClickAdmission: Sendable {
        /// The item is already authorized; carries a grant-bound `PressAuthorization` that survives normal
        /// presentation close while stopping on a real relock or Zen start.
        case authorized(authorization: PressAuthorization, mintedItemGrantID: UInt64?)
        /// The item requires its own Touch ID / password prompt (e.g., another locked section covers its app);
        /// callers let `clickConcealedItem` prompt via `admitItemPress` unless a real relock or Zen start lands
        /// while the presentation closes.
        case needsPrompt(securityGeneration: Int, zenStarts: Int)

        var authorization: PressAuthorization? {
            if case let .authorized(auth, _) = self { return auth }
            return nil
        }

        var mintedItemGrantID: UInt64? {
            if case let .authorized(_, id) = self { return id }
            return nil
        }
    }

    /// Captures authorization synchronously before a presentation (such as the Rebrab Bar) closes,
    /// minting an independent per-item grant capped at the covering grant's deadline only when a
    /// lockable section covers the item, so closing the panel does not revoke the open without ever
    /// extending a grant's lifetime, or returning `.needsPrompt` when the item still needs its own prompt.
    func beginPresentationClick(
        _ identifier: String,
        isConcealed: Bool
    ) -> PresentationClickAdmission {
        _ = isConcealed
        if needsItemGrant(identifier) {
            return .needsPrompt(securityGeneration: securityGeneration, zenStarts: zenStarts)
        }
        let key = SectionLayoutRecord.key(identifier)
        let mintedID: UInt64? = if let cap = coveringGrantDeadline(forKey: key) {
            giveReturningID(item: key, maxDeadline: cap, isAuthenticated: false)
        } else {
            nil
        }
        let authorization = captureAuthorization(
            scope: .item(key: key, boundGrant: boundGrant(forKey: key, mintedItemGrantID: mintedID)),
            deputy: nil
        )
        return .authorized(authorization: authorization, mintedItemGrantID: mintedID)
    }

    /// Authorizes one item press (asking via Touch ID or password when needed) and binds the exact
    /// grant or unprotected state and Zen epoch into a `PressAuthorization` carried to every OS submission sink.
    ///
    /// When a locked section still covers `identifier` and another open's item grant currently
    /// admits it, mints this open's own independent item grant ID without re-prompting, capped at
    /// the covering grant's earliest current deadline so repeated opens can never extend the lock.
    func admitItemPress(
        _ identifier: String,
        origin: RevealOrigin,
        isConcealed: Bool,
        deputy: DeputyAdmission? = nil,
        trigger: ItemActivationTrigger = .interactive
    ) async -> (authorization: PressAuthorization, mintedItemGrantID: UInt64?)? {
        _ = isConcealed
        guard deputy?.isStillValid() != false, !isTerminating else { return nil }
        if trigger == .external, menuBarManager?.zenRefusesOpen(identifier) == true { return nil } // Zen: on show only (MB-REV-016b)
        let key = SectionLayoutRecord.key(identifier)
        let mintedID: UInt64?
        if needsItemGrant(identifier) {
            guard origin == .request else { return nil }
            let asked = securityGeneration
            let zen = zenStarts
            let result = await authorizeResult(.reveal)
            guard result.outcome == .granted,
                  securityGeneration == asked,
                  zenStarts == zen,
                  deputy?.isStillValid() != false,
                  !isTerminating
            else {
                return nil
            }
            mintedID = giveReturningID(
                item: key,
                authenticatedAt: result.authenticatedAt,
                isAuthenticated: true
            )
        } else if isCoveredOnlyByExistingItemGrant(key: key) {
            guard let cap = earliestCurrentItemGrantDeadline(forKey: key) else { return nil }
            mintedID = giveReturningID(item: key, maxDeadline: cap, isAuthenticated: false)
        } else {
            mintedID = nil
        }
        let authorization = captureAuthorization(
            scope: .item(key: key, boundGrant: boundGrant(forKey: key, mintedItemGrantID: mintedID)),
            deputy: deputy
        )
        guard authorization.isStillAuthorized else {
            if let mintedID { endItemGrant(key, id: mintedID) }
            return nil
        }
        return (authorization, mintedID)
    }

    /// Authorizes a locked-mode `rebrab://proxy-press?bundle=X` once with `deputy` carried
    /// through Touch ID so revoking the deputy during the prompt never mints a usable grant,
    /// returning the exact admitted identifier, `PressAuthorization`, and owned item grant ID.
    func admitProxyItemPress(
        candidates: [String],
        bundle: String,
        deputy: DeputyAdmission?,
        isConcealed: (String) -> Bool = { _ in true }
    ) async -> (identifier: String, authorization: PressAuthorization, mintedItemGrantID: UInt64?)? {
        guard deputy?.isStillValid() != false, !isTerminating else { return nil }
        let locked = lockedSections
        if !locked.isEmpty {
            let appLocked = bundleHasLockedItem(bundle) || candidates.contains(where: needsItemGrant)
            guard appLocked else {
                guard candidates.count == 1, let first = candidates.first,
                      let admitted = await admitItemPress(
                          first,
                          origin: .request,
                          isConcealed: isConcealed(first),
                          deputy: deputy,
                          trigger: .external
                      )
                else { return nil }
                return (first, admitted.authorization, admitted.mintedItemGrantID)
            }
            guard candidates.count == 1,
                  let admitted = await admitItemPress(candidates[0], origin: .request, isConcealed: true, deputy: deputy, trigger: .external)
            else { return nil }
            guard !needsItemGrant(candidates[0]) else {
                if let minted = admitted.mintedItemGrantID {
                    endItemGrant(SectionLayoutRecord.key(candidates[0]), id: minted)
                }
                return nil
            }
            return (candidates[0], admitted.authorization, admitted.mintedItemGrantID)
        }
        guard candidates.count == 1,
              let admitted = await admitItemPress(
                  candidates[0],
                  origin: .request,
                  isConcealed: isConcealed(candidates[0]),
                  deputy: deputy,
                  trigger: .external
              )
        else { return nil }
        return (candidates[0], admitted.authorization, admitted.mintedItemGrantID)
    }

    /// Builds a lock-free `.processOnly` authorization for `rebrab://proxy-press?bundle=X`; none during Zen (MB-REV-016b).
    func processOnlyAuthorization(bundle: String, deputy: DeputyAdmission?) -> PressAuthorization? {
        guard menuBarManager?.isZenModeActive != true else { return nil }
        let authorization = captureAuthorization(scope: .processOnly(bundle: bundle), deputy: deputy)
        return authorization.isStillAuthorized ? authorization : nil
    }

    /// Syncs the commit gate, then captures its state and scope, read after the sync, in one authorization.
    private func captureAuthorization(
        scope: @autoclosure () -> PressAuthorization.Scope,
        deputy: DeputyAdmission?
    ) -> PressAuthorization {
        syncCommitState()
        let scope = scope()
        return PressAuthorization(
            gate: commitGate,
            capturedSecurityGeneration: securityGeneration,
            capturedZenStarts: zenStarts,
            scope: scope,
            deputy: deputy
        )
    }

    private func isCoveredOnlyByExistingItemGrant(key: String) -> Bool {
        let locked = lockedSections
        guard !locked.isEmpty, isOpenedItem(key), let assignment = layoutAssignment else { return false }
        return RevealLockOwners.needsGrant(key, in: assignment, locked: locked)
    }

    private func earliestCurrentItemGrantDeadline(forKey key: String) -> ContinuousClock.Instant? {
        itemGrants[key]?.filter(isCurrent).map(\.deadline).min()
    }

    /// The earliest deadline of the grant(s) currently covering `key` under any active lock switch,
    /// using the exact same coverage rule as `RevealLockOwners.needsGrant` so an app's Visible item
    /// does not cause an unrelated locked sibling section to block Bar handoff.
    private func coveringGrantDeadline(forKey key: String) -> ContinuousClock.Instant? {
        if isCoveredOnlyByExistingItemGrant(key: key) {
            return earliestCurrentItemGrantDeadline(forKey: key)
        }
        let lockable = Set([MenuBarSectionName.hidden, .alwaysHidden].filter(settings.locks))
        guard let assignment = layoutAssignment else { return nil }
        let coveringSections = RevealLockOwners.coveringLockSections(of: key, in: assignment, locked: lockable)
        guard !coveringSections.isEmpty else { return nil }
        let deadlines = coveringSections.compactMap { section -> ContinuousClock.Instant? in
            guard let grant = sectionGrants[section], isCurrent(grant) else { return nil }
            return grant.deadline
        }
        guard deadlines.count == coveringSections.count else { return nil }
        return deadlines.min()
    }

    private func boundGrant(forKey key: String, mintedItemGrantID: UInt64?) -> PressAuthorization.BoundGrant {
        if let mintedItemGrantID {
            return .itemGrant(id: mintedItemGrantID)
        }
        let lockable = Set([MenuBarSectionName.hidden, .alwaysHidden].filter(settings.locks))
        if let assignment = layoutAssignment {
            let covering = RevealLockOwners.coveringLockSections(of: key, in: assignment, locked: lockable)
            for section in [MenuBarSectionName.alwaysHidden, .hidden] where covering.contains(section) {
                if let grant = sectionGrants[section], isCurrent(grant) {
                    return .sectionGrant(section: section, id: grant.id)
                }
            }
        }
        return .unprotected
    }
}
