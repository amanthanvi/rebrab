//
//  TriggerEngine+Profile.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension TriggerEngine {
    /// The verified host identifies the source independently of the request ID.
    public enum ProfileCommitOrigin: Sendable {
        case trigger
        case independent
    }

    enum ProfileRequestState {
        case pending
        /// Settings changed, but the retry has no terminal result yet.
        case provisional
        /// An edit retired the rule, but an admitted change can still update the active profile.
        case observationOnly
        /// A later independent choice takes precedence over the result.
        case overridden
        case settled

        var mayOwn: Bool { self == .pending || self == .provisional }
    }

    var effectiveProfileID: UUID? { expected?.request.profileID ?? currentProfileID }

    /// In synchronized mode both the settings owner and any newer challenger must be settled.
    var hasRestoreAuthority: Bool {
        pause == nil || (isCurrentSessionConfirmed && lastSent?.state == .settled)
    }

    private var activeProfileWinner: Trigger? {
        triggers.first { active.contains($0.id) && $0.profileSwitch != nil }
    }

    /// Only the current request and a still-owned settings retry can accept a result.
    private func sentProfile(matching requestID: String?) -> SentProfile? {
        if let sent = lastSent, requestID == sent.request.requestID.uuidString { return sent }
        guard let owner = pause?.provisionalOwner, requestID == owner.request.requestID.uuidString else { return nil }
        return owner
    }

    /// Report an independent choice or snapshot here, even if the change carries another client's tag.
    /// An apply that left only settings names the attempted profile and has no active ID.
    public func profileDidChange(to id: UUID?, attempted: UUID? = nil, session: UUID? = nil) {
        guard acceptsHostSession(session) else { return }
        currentProfileID = id
        if pause != nil {
            // An independent choice (even a refused pick leaving the same ID) ends ownership.
            relinquishProfile()
            awaitingProfileReport = false
            reconcile()
            return
        }
        // Rebrab applying the winner's own profile again, for a Space, spacing or settle, isn't your choice (N5), even
        // when that reapply leaves only its settings (B-2).
        let named = id ?? attempted
        if let winner = conditionWinner, named != winner.target { conditionWasOverridden = true }
        expected?.cancel()
        expected = nil
        if var session = profile {
            session.overridden = named != session.applied
            profile = session
            isCurrentSessionConfirmed = !session.overridden && session.applied == named
        }
        adoptSavedSession()
        stopWaitingForProfile()
        onChange?()
    }

    /// Match the request, profile and episode. Only the ordinary engine accepts an omitted episode.
    @discardableResult
    public func profileApplyFinished(_ reply: ThawProfileReplies.Applied, session: UUID? = nil) -> Bool {
        guard acceptsHostSession(session), let sent = sentProfile(matching: reply.requestID),
              reply.profileID == sent.request.profileID,
              reply.episodeGeneration.map({ $0 == sent.request.episodeGeneration }) ?? (pause == nil)
        else { return false }
        // A second answer to a request already settled is stale.
        guard sent.state != .settled else { return false }
        if reply.retryPending {
            // Rebrab tries once more at the next readable settle and answers again; until then only what it already
            // changed is recorded.
            if reply.settingsApplied { adopt(sent, fullyApplied: false, retryPending: true) }
            onChange?()
            return true
        }
        let ended = settle(sent)
        if reply.outcome == .applied {
            adopt(sent, fullyApplied: true)
        } else if reply.outcome != .superseded, reply.settingsApplied {
            adopt(sent, fullyApplied: false)
        } else if pause != nil, sent.state == .provisional {
            profile = nil
            isCurrentSessionConfirmed = false
        }
        reconcileAfterResult(sent, ended: ended && reply.outcome != .superseded)
        onChange?()
        return true
    }

    /// For synchronized engines pass only host-attested Triggers commits as `.trigger`. An unmatched
    /// one is stale. Use `.independent` for other clients, even when they supplied a request ID.
    /// The ordinary engine retains its original fallback for unmatched tags.
    public func profileCommitted(
        requestID: String,
        activeProfileID: UUID?,
        attempted: UUID?,
        session: UUID? = nil,
        origin: ProfileCommitOrigin = .trigger
    ) {
        guard acceptsHostSession(session) else { return }
        guard origin == .trigger, let sent = sentProfile(matching: requestID),
              (activeProfileID ?? attempted).map({ $0 == sent.request.profileID }) ?? (pause == nil)
        else {
            if origin == .independent || pause == nil {
                profileDidChange(to: activeProfileID, attempted: attempted, session: session)
            }
            return
        }
        guard sent.state != .settled else { return }
        if activeProfileID != nil {
            let ended = settle(sent)
            adopt(sent, fullyApplied: true)
            reconcileAfterResult(sent, ended: ended)
        } else {
            // Only its settings: a retry may still follow, and the reply says whether one does.
            adopt(sent, fullyApplied: false, retryPending: true)
        }
        onChange?()
    }

    private func reconcileAfterResult(_ sent: SentProfile, ended: Bool) {
        // Either terminal result can arrive last after both conditions have cleared.
        let canFinish = pause != nil && profile != nil && activeProfileWinner == nil && hasRestoreAuthority
        if canFinish || sent.state == .observationOnly || (ended && sent.state.mayOwn) { reconcileProfile() }
    }

    /// Marks the last request answered and stops waiting for it. Whether its condition ended meanwhile; unknown, and
    /// so checked again, when the wait had already gone.
    private func settle(_ sent: SentProfile) -> Bool {
        guard sent.request == lastSent?.request else {
            // Settling an older settings retry must leave the challenger's wait intact.
            pause?.provisionalOwner = nil
            return false
        }
        pause?.endObservationWait()
        lastSent?.state = .settled
        guard let pending = expected, pending.request == sent.request else { return true }
        pending.cancel()
        expected = nil
        return pending.conditionEnded
    }

    private func adopt(_ sent: SentProfile, fullyApplied: Bool, retryPending: Bool = false) {
        guard sent.state != .overridden else { return }
        currentProfileID = fullyApplied ? sent.request.profileID : nil
        guard sent.state.mayOwn else {
            profile = nil
            isCurrentSessionConfirmed = false
            return
        }
        if let winner = conditionWinner, winner.target == sent.request.profileID { conditionWasOverridden = false }
        var session = sent.candidate
        if pause != nil { session?.confirmingRequest = sent.request.requestID }
        if !fullyApplied { session?.settingsOnly = true }
        profile = session
        isCurrentSessionConfirmed = session != nil && (pause == nil || !retryPending)
        if session != nil, retryPending {
            var provisional = sent
            provisional.state = .provisional
            pause?.provisionalOwner = provisional
            if lastSent?.request == sent.request { lastSent = provisional }
        }
    }

    /// Rebrab authentically reported that no profile is active: drops any stale active profile,
    /// pending confirmation expectations, and saved restore ownership, then releases the hold.
    public func activeProfileCleared(session: UUID? = nil) {
        if pause != nil {
            profileDidChange(to: nil, session: session)
            return
        }
        currentProfileID = nil
        isCurrentSessionConfirmed = false
        expected?.cancel()
        expected = nil
        adoptionTimer?()
        adoptionTimer = nil
        isHoldingAdoptedSession = false
        if savedSession != nil {
            savedSession = nil
            onSessionChange?(profile)
        }
        if var session = profile {
            session.overridden = true
            session.restoreTo = nil
            profile = session
        }
        if awaitingProfileReport {
            awaitingProfileReport = false
        }
        reconcile()
    }

    /// Rebrab answered or didn't, with no profile named. The triggers already acting go ahead without
    /// knowing which profile to switch back to. The switch left from before a restart is kept, to be taken
    /// up if a profile is named later.
    public func stopWaitingForProfile() {
        guard pause == nil, awaitingProfileReport else { return }
        awaitingProfileReport = false
        reconcile()
    }

    /// Re-arms the startup wait after an authenticated host socket disconnect so Triggers suspends
    /// profile switching until reconnect delivers a fresh authenticated snapshot.
    public func rearmAwaitingProfileReport(session: UUID? = nil) {
        guard acceptsHostSession(session) else { return }
        resetSession(nil, zen: false)
        awaitingProfileReport = true
    }

    /// Takes up the switch left from before a restart, once, when the active profile is first named: if it is
    /// still the one in force it carries on, and if not you changed profile while the module was away.
    private func adoptSavedSession() {
        guard let saved = savedSession else { return }
        savedSession = nil
        let stale = saved.restoreRequestedAt.map { environment.now.timeIntervalSince($0) > Self.restoreRetryWindow } ?? false
        if saved.applied == currentProfileID, profile == nil, !stale {
            profile = saved
            isCurrentSessionConfirmed = !saved.overridden
            holdAdoptedSession()
            if !awaitingProfileReport {
                reconcile()
            }
        } else {
            onSessionChange?(profile)
        }
    }

    /// A switch taken up from before a restart stays while its trigger gets its first reading and waits
    /// out its delay, so it isn't undone and done again. It never stays past the grace period.
    private func holdAdoptedSession() {
        isHoldingAdoptedSession = true
        adoptionTimer?()
        // Long enough for its trigger to get a reading and wait out its own delay.
        let delay = triggers.first { $0.id == profile?.owner }?.delaySeconds ?? 0
        adoptionTimer = clock.after(max(unknownGrace, delay + debounce)) { [weak self] in
            self?.isHoldingAdoptedSession = false
            self?.adoptionTimer = nil
            self?.reconcile()
        }
    }

    /// Whether the session just taken up should stay, because its trigger may yet start.
    private func shouldKeepAdopted(_ session: TriggerProfileSession) -> Bool {
        guard let owner = triggers.first(where: { $0.id == session.owner }), owner.isEnabled else { return false }
        // Also while the trigger waits out its delay, which may begin after the hold's own time is up.
        if pending[owner.id]?.wantsActive == true { return true }
        return isHoldingAdoptedSession && owner.condition.evaluate(in: environment) != .no
    }

    /// The trigger whose profile is in force now, and that you haven't overridden; nil when none is.
    public var profileOverrideOwner: UUID? {
        guard let session = profile, !session.overridden, session.settingsOnly != true, active.contains(session.owner) else { return nil }
        return session.owner
    }

    /// Ends the profile a trigger switched to, now, while its condition still holds (PRF-014): the profile from
    /// before comes back, and the trigger leaves yours alone until its condition ends and holds again, as when you
    /// pick a profile yourself. False when that trigger's profile isn't in force.
    @discardableResult
    public func endProfileOverride(of trigger: UUID) -> Bool {
        guard var session = profile, session.owner == trigger, profileOverrideOwner == trigger else { return false }
        session.overridden = true
        conditionWasOverridden = true
        let mayRestore = hasRestoreAuthority && (pause == nil || hasKnownCondition(trigger))
        if pause == nil {
            profile = session
        } else {
            relinquishProfile()
        }
        if mayRestore, let back = session.restoreTo, back != effectiveProfileID {
            requestProfile(back, restoring: session)
        }
        onChange?()
        return true
    }

    private func cancelPendingProfile() {
        guard let pending = expected else { return }
        pending.cancel()
        expected = nil
    }

    private func relinquishProfile() {
        if lastSent?.state == .observationOnly, let winner = activeProfileWinner, let target = winner.profileSwitch {
            // A manual choice also wins over a condition that became true during the wait.
            conditionWinner = (winner.id, target.id)
        }
        pause?.endObservationWait()
        if conditionWinner != nil { conditionWasOverridden = true }
        cancelPendingProfile()
        if lastSent?.state != .settled { lastSent?.state = .overridden }
        profile = nil
        isCurrentSessionConfirmed = false
    }

    func hasKnownCondition(_ id: UUID) -> Bool {
        guard let trigger = triggers.first(where: { $0.id == id }), trigger.isEnabled else { return true }
        return trigger.condition.evaluate(in: environment, isActive: active.contains(id)) != .unknown
    }

    func requestProfile(_ id: UUID, candidate: TriggerProfileSession? = nil, restoring: TriggerProfileSession? = nil) {
        guard canAct, pause?.waitingForObservation != true, pause == nil || !awaitingProfileReport else { return }
        guard pause == nil || restoring == nil || restoring?.confirmingRequest != nil else { return }
        cancelPendingProfile()
        let request = TriggerProfileRequest(profileID: id, requestID: UUID(), episodeGeneration: UUID(), restoringRequest: restoring?.confirmingRequest)
        let cancel = clock.after(Self.confirmationWindow) { [weak self] in
            if self?.expected?.request == request { self?.expected = nil }
        }
        expected = ExpectedProfile(request: request, candidate: candidate, cancel: cancel)
        lastSent = SentProfile(request: request, candidate: candidate)
        profileRequests += 1
        outputs.applyProfile(request)
    }

    func reconcileProfile() {
        guard canAct, !awaitingProfileReport, pause?.waitingForObservation != true else { return }
        let winner = activeProfileWinner
        guard pause == nil || canReconcileProfile(winner) else { return }
        guard let winner, let switchTo = winner.profileSwitch else {
            conditionWinner = nil
            if expected?.candidate != nil { expected?.conditionEnded = true }
            // Keep a provisional owner correlated until the host makes its terminal decision.
            guard let session = profile, hasRestoreAuthority, !shouldKeepAdopted(session) else { return }
            isHoldingAdoptedSession = false
            isCurrentSessionConfirmed = false
            profile = nil
            if session.restores, !session.overridden, let back = session.restoreTo, back != effectiveProfileID {
                requestProfile(back, restoring: session)
            }
            return
        }
        if conditionWinner?.owner == winner.id, conditionWinner?.target == switchTo.id { return }
        // A provisional retry retained across a clear belongs to the previous episode.
        // Keep its reply correlated, but let a newly active rule make its own request.
        let replacingRetry = pause?.provisionalOwner?.conditionEnded == true
        conditionWinner = (winner.id, switchTo.id)
        conditionWasOverridden = false
        if !replacingRetry, let session = profile, session.owner == winner.id, session.applied == switchTo.id { return }
        // A pending restore may already have changed the host. Request the new winner while
        // preserving the restore target from before the previous condition took effect.
        let inPlace = expected?.candidate == nil ? effectiveProfileID : currentProfileID
        let restoreTo = profile.map { $0.overridden ? currentProfileID : $0.restoreTo } ?? inPlace
        let candidate = TriggerProfileSession(owner: winner.id, applied: switchTo.id, restoreTo: restoreTo, restores: switchTo.restorePrevious)
        if currentProfileID == switchTo.id, expected == nil {
            guard pause == nil else { return }
            cancelPendingProfile()
            profile = candidate
            isCurrentSessionConfirmed = true
        } else {
            requestProfile(switchTo.id, candidate: candidate)
        }
    }

    private func canReconcileProfile(_ winner: Trigger?) -> Bool {
        if let winner, winner.condition.evaluate(in: environment, isActive: true) != .yes { return false }
        guard let session = profile else { return true }
        return hasKnownCondition(session.owner) && pending[session.owner]?.wantsActive != true
    }

    /// Runs from `stop(restoreProfile: true)` after all active triggers are cleared.
    /// When disconnected (`awaitingProfileReport == true`), only a switch the host confirmed for the
    /// current session is restored (Sol B1).
    func restoreProfileOnStop() {
        guard pause == nil else { return }
        if awaitingProfileReport {
            guard isCurrentSessionConfirmed else { return }
        }
        guard let session = profile else { return }
        isHoldingAdoptedSession = false
        isCurrentSessionConfirmed = false
        profile = nil
        if session.restores, !session.overridden, let back = session.restoreTo, back != effectiveProfileID {
            requestProfile(back, restoring: session)
        }
    }
}
