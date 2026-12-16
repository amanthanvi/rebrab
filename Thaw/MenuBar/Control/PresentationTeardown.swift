//
//  PresentationTeardown.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension RebrabSectionController {
    /// A menu opened under one hiding method must not keep that owner's switch on
    /// under a different method. Retire every grant, including overlapping opens.
    func endPresentationsForModeChange() {
        for key in Array(presenting) {
            concealTemporarilyRevealedItem(key)
        }
        endClockActivationBridge()
        hideRevealedSections()
    }

    /// Standard gives back its temporary switches. Per-app must finish the last pass with no
    /// temporary exceptions. Keep the current layout, including edits made during
    /// the reveal. A stand-down belongs to recovery, which must never be undone.
    func finishPresentationsForExit(within limit: Duration = .milliseconds(1200)) async {
        isEndingSession = true
        guard isHidingAvailable else { return }
        endPresentationsForModeChange()
        guard hider.isPerApp else {
            if let mechanism = hider as? MenuBarMechanism {
                await mechanism.releaseStandardAppleItems(atExit: true, revision: mechanism.advanceAppleRevision())
            }
            return
        }
        let ticket = applyTicket()
        guard await waitForApply(through: ticket, within: limit) else {
            diagLog.warning("Per-app concealment was still pending at exit")
            return
        }
        if let mechanism = hider as? MenuBarMechanism, mechanism.hidingProblem != nil {
            diagLog.warning("Per-app concealment could not be verified at exit")
        }
    }
}

extension AppState {
    /// Called only for an ordinary quit or the final exit of a successful restart.
    func finishTransientVisibility() async {
        menuBarManager.nativeAppHidingExperiment.prepareForTermination()
        guard let controller = menuBarManager.sectionController as? RebrabSectionController,
              controller.isHidingAvailable, MenuBarControlSession.shared.activeExclusiveOperation == nil
        else { return }
        await controller.finishPresentationsForExit()
        guard controller.isHidingAvailable, MenuBarControlSession.shared.activeExclusiveOperation == nil else { return }
        await itemManager.restoreTemporaryPlacement()
    }
}
