//
//  MenuBarMechanism+StandardHiding.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel

extension MenuBarMechanism {
    func wireStandardReplay() {
        standard.assertionChanged = { [weak self] in
            guard let self, mode == .standard else { return }
            invalidateLeftoverReplayPlan()
        }
    }

    func applyStandard(_ plan: HidingPlan, presenting: Set<String>) async -> HidingApplyOutcome {
        do {
            try await standard.apply(
                hidden: plan.hiddenApps.subtracting(presenting),
                hiddenSystemItems: Self.systemItems(for: plan.hiddenSystemTitles),
                alwaysAllowed: ThawMenuBarIdentity.ownedBundleIdentifiers.union(plan.shownApps).union(presenting)
                    .union(TestingWriteScope.runningAppsOutsideScope()),
                keepingAssertion: !presenting.isEmpty,
                needingAssertion: plan.hiddenSystemTitles.contains { Self.systemItem(forTitle: $0) == nil }
            )
            lastHidingError = nil
            if !standard.concealedBundleIDs.isEmpty {
                let replay = reservePendingLeftoverReplay()
                _ = await replay?.value
            }
            return .applied(plan)
        } catch {
            lastHidingError = "\(error)"
            diagLog.error("Standard hiding failed: \(DiagnosticLogger.errorCode(error))")
            return standard.isActive ? .failed : .applied(HidingPlan())
        }
    }
}
