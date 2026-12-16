//
//  MenuBarMechanism+AppleItems.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel

extension MenuBarMechanism {
    nonisolated static func confirmedAppleHides(in journal: Journal?) -> Set<AppleMenuSwitch> {
        Set(journal?.appleHides.compactMap { $0.value.confirmed ? $0.key : nil } ?? [])
    }

    @discardableResult
    func advanceAppleRevision() -> UInt64 {
        leftoverReplay.appleRevision.withLock {
            $0 &+= 1
            return $0
        }
    }

    func isCurrentAppleRevision(_ revision: UInt64) -> Bool {
        leftoverReplay.appleRevision.withLock { $0 == revision }
    }

    /// The application list and the Apple switches are independent, even when several Apple
    /// items share SystemUIServer. An obsolete plan may not start another preference write.
    func applyPerApp(_ plan: HidingPlan, presenting: Set<String>, revision: UInt64) async -> HidingApplyOutcome {
        // The Layout preference changes before its observer has installed Standard.
        // This gap is not consent to undo the old mode’s switches.
        if !Defaults.bool(forKey: .enableNativeAppHiding), hasJournaledAppleHides { return .failed }
        let consent = AppleMenuItems.hasConsent
        let version = leftoverReplay.version
        let generation = version.withLock { $0.generation }
        let apps = plan.hiddenApps.subtracting(presenting).filter { !AppleMenuItems.isSwitchHost($0) }
        await applyPerApp(hide: apps)
        guard version.withLock({ $0.generation == generation }), isCurrentAppleRevision(revision),
              mode == .perApp, consent == AppleMenuItems.hasConsent else { return .superseded }
        let apple = await applyAppleItems(plan, perApp: true, revision: revision)
        guard version.withLock({ $0.generation == generation }), isCurrentAppleRevision(revision), mode == .perApp else { return .superseded }
        return .applied(plan.restricted(toApps: perAppHidden, apple: apple))
    }

    /// An Apple switch that still protects a section needs an active, certain assertion
    /// covering its own item or host. The assertion alone never covers Time Machine or the Input menu.
    func deferredAppleRestores(_ plan: HidingPlan) -> Set<AppleMenuSwitch> {
        var deferred = plan.protectedAppleItems.union(plan.appleItems.requested)
        let agent = SharedConstants.menuBarHostingBundleID
        let identifiers = plan.concealedIdentifiers.union(plan.hiddenSystemTitles.map { agent + ":" + $0 })
        guard standard.hasReliableAssertion else { return deferred }
        for key in identifiers {
            guard let item = AppleMenuItems.identify(key), item != .timeMachine, item != .textInput,
                  let (owner, title) = MenuBarItemTag.persistentIdentifierParts(key) else { continue }
            if owner == agent ? plan.hiddenSystemTitles.contains(title) : standard.concealedBundleIDs.contains(owner) {
                deferred.remove(item)
            }
        }
        return deferred
    }

    /// The switch remains journaled if a lock or incomplete handoff prevents restoration.
    /// Each method needs its own explicit consent before starting a hide.
    func applyAppleItems(_ plan: HidingPlan, perApp: Bool, revision: UInt64) async -> Set<AppleMenuSwitch> {
        guard !TestingWriteScope.isRestricted, isHidingAllowed, standDownReason == nil,
              isAccessibilityTrusted(), isPerApp == perApp,
              Defaults.bool(forKey: .enableNativeAppHiding) == perApp, isCurrentAppleRevision(revision) else { return [] }
        guard !leftoverReplay.endingStandard else { return [] }
        let consent = perApp ? AppleMenuItems.hasConsent : AppleMenuItems.hasStandardConsent
        let managed = consent && plan.standardAppleItems ? AppleMenuItems.standardSwitches : []
        let allowed = perApp && consent ? Set(AppleMenuSwitch.allCases) : managed
        let desired = plan.appleItems.requested.intersection(allowed).subtracting(appleItemsLeftAlone)
        leftoverReplay.verifiedStandardItems.formIntersection(managed.intersection(plan.protectedAppleItems))
        let evidence = plan.appleItems.observed.union(leftoverReplay.verifiedStandardItems)
        guard !desired.isEmpty || hasJournaledAppleHides else { return [] }
        let deferred = perApp ? plan.protectedAppleItems.subtracting(desired) : deferredAppleRestores(plan).subtracting(managed)
        let selected = Set(AppleMenuSwitch.allCases).subtracting(deferred)
        let release = consent ? [] : AppleMenuItems.standardSwitches.subtracting(plan.configuredAppleLocks)
        guard grantState(.tracked).isUsableForWrites else {
            lastHidingError = Self.trackedGrantMissing
            return []
        }
        if !perApp, !desired.isEmpty { leftoverReplay.standardSwitchPassStarted = true }
        let control = control
        let authorize = appleWriteAuthorization(perApp: perApp, consent: consent, revision: revision)
        let result = await Task.detached(priority: .userInitiated) {
            try control.reconcileAppleItems(
                hiding: desired,
                observed: evidence,
                only: selected,
                standard: !perApp,
                restoringStandard: release,
                authorizeBeforeWrite: authorize
            )
        }.result
        noteJournalChanged()
        guard isCurrentAppleRevision(revision) else { return [] }
        if case let .success(outcome) = result {
            if outcome.accessLapsed { noteAccessLapsed(.tracked) }
            leftoverReplay.verifiedStandardItems.formUnion(outcome.hidden.intersection(managed))
            leftoverReplay.verifiedStandardItems.subtract(outcome.leftAlone)
            appleItemsLeftAlone.formUnion(outcome.leftAlone)
            if outcome.failures.isEmpty { return outcome.hidden }
        }
        let failure = String(localized: "Some Apple menu bar switches couldn’t be verified. Check System Settings › Menu Bar and Rebrab’s access to Control Center.")
        lastHidingError = [lastHidingError, failure].compactMap(\.self).joined(separator: " ")
        if case let .success(outcome) = result { return outcome.hidden }
        return []
    }

    private func appleWriteAuthorization(perApp: Bool, consent: Bool, revision: UInt64) -> @Sendable () throws -> Void {
        let current = leftoverReplay.appleRevision
        let signal = standDownSignal
        let leaving = leavingPerAppSignal
        let trust = LiveAccessibilityTrust.makeUnderLockGuard(isTrusted: isAccessibilityTrusted)
        let version = leftoverReplay.version
        let generation = version.withLock { $0.generation }
        return {
            try trust()
            guard !signal.isRaised, !perApp || !leaving.isRaised,
                  Defaults.bool(forKey: .enableNativeAppHiding) == perApp,
                  consent == (perApp ? AppleMenuItems.hasConsent : AppleMenuItems.hasStandardConsent),
                  current.withLock({ $0 == revision }), version.withLock({ $0.generation == generation })
            else { throw CancellationError() }
        }
    }
}

extension MenuBarMechanism {
    /// Restore only switches Standard owns, even if an older Per-app entry has
    /// the same host. A stopped or superseded apply cannot conceal them again.
    func releaseStandardAppleItems(atExit: Bool, revision: UInt64) async {
        guard isLiveSystemAllowed, isHidingAllowed, mode == .standard, !TestingWriteScope.isRestricted,
              standDownReason == nil, isAccessibilityTrusted() else { return }
        if atExit { leftoverReplay.endingStandard = true }
        guard leftoverReplay.standardSwitchPassStarted || hasJournaledAppleHides else { return }
        let control = control
        let current = leftoverReplay.appleRevision
        let version = leftoverReplay.version
        let signal = standDownSignal
        let trust = LiveAccessibilityTrust.makeUnderLockGuard(isTrusted: isAccessibilityTrusted)
        let selected = AppleMenuItems.standardSwitches.subtracting(atExit ? [] : leftoverReplay.standardLocks)
        let result = await Task.detached(priority: .userInitiated) {
            try control.reconcileAppleItems(hiding: [], only: [], restoringStandard: selected) {
                try trust()
                guard !signal.isRaised, version.withLock({ $0.mode != .perApp }),
                      atExit || current.withLock({ $0 == revision }) else { throw CancellationError() }
            }
        }.result
        noteJournalChanged()
        if case let .success(report) = result, report.failures.isEmpty {
            appleItemsLeftAlone.formUnion(report.leftAlone)
            return
        }
        diagLog.warning("Standard could not restore every Apple switch. Outstanding changes remain journaled.")
    }

    func stopStandardAppleItems() {
        let revision = advanceAppleRevision()
        guard isHidingAllowed, isLiveSystemAllowed, mode == .standard,
              !leftoverReplay.endingStandard, leftoverReplay.standardSwitchPassStarted else { return }
        Task { [weak self] in await self?.releaseStandardAppleItems(atExit: false, revision: revision) }
    }
}
