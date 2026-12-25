//
//  MenuBarMechanism+StandardHiding.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel

extension MenuBarMechanism {
    /// A switch-only hide or an absent owner needs no event interception. Conversely,
    /// a presentation can retain the assertion even after the last hidden app is shown.
    func requiresClockBridge(for _: HidingPlan) -> Bool {
        standard.isActive && !standard.isTemporaryZen
    }

    /// Never interpret this as a request to show all in another mode.
    /// Only retire the assertion. Apple verification, locks and journal stay intact.
    func applyClockRelease(_ plan: HidingPlan) -> HidingApplyOutcome {
        guard mode == .standard else { return .superseded }
        standard.stop()
        return .applied(plan)
    }

    func wireStandardReplay() {
        standard.temporaryZenAuthorized = { [weak self] in self?.permitsPerAppZen == true }
        standard.assertionChanged = { [weak self] in
            guard let self, mode == .standard else { return }
            invalidateLeftoverReplayPlan(includingApple: false)
        }
    }

    func applyStandard(_ plan: HidingPlan, presenting: Set<String>, revision: UInt64) async -> HidingApplyOutcome {
        guard !leftoverReplay.endingStandard else { return .applied(HidingPlan()) }
        leftoverReplay.standardLocks = plan.configuredAppleLocks
        do {
            try await standard.apply(
                hidden: plan.hiddenApps.subtracting(presenting).filter { !AppleMenuItems.isSharedHost($0) },
                hiddenSystemItems: Self.systemItems(for: plan.hiddenSystemTitles),
                alwaysAllowed: ThawMenuBarIdentity.ownedBundleIdentifiers.union(plan.shownApps).union(presenting)
                    .union(TestingWriteScope.runningApps(inScope: false)),
                keepingAssertion: !presenting.isEmpty,
                needingAssertion: plan.hiddenSystemTitles.contains { Self.systemItem(forTitle: $0) == nil }
            )
            guard isCurrentAppleRevision(revision), mode == .standard else { return .superseded }
            lastHidingError = nil
            if !standard.concealedBundleIDs.isEmpty {
                let replay = reservePendingLeftoverReplay()
                _ = await replay?.value
            }
            guard isCurrentAppleRevision(revision), mode == .standard else { return .superseded }
            // A failed activation can be reported as an empty plan. Only this success
            // branch may transfer individual switches to the newly installed protection.
            let apple = await applyAppleItems(plan, perApp: false, revision: revision)
            guard isCurrentAppleRevision(revision), mode == .standard else { return .superseded }
            return .applied(plan.confirmingStandardAppleItems(apple))
        } catch {
            guard isCurrentAppleRevision(revision), mode == .standard else { return .superseded }
            lastHidingError = "\(error)"
            diagLog.error("Standard hiding failed: \(DiagnosticLogger.errorCode(error))")
            return standard.isActive ? .failed : .applied(HidingPlan())
        }
    }
}
