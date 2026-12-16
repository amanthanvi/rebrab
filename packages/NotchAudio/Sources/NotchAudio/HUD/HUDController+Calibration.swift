//
//  HUDController+Calibration.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI

extension HUDController {
    var feedbackOn: @Sendable () -> Bool {
        parts.feedbackOn ?? HUDSourceReads.readFeedback
    }

    var verification: HUDVerification {
        HUDVerification(
            volume: baseVerification.volume || calibration.active[.volume] != nil,
            brightness: baseVerification.brightness || calibration.active[.brightness] != nil
        )
    }

    /// Only a Settings action enables replacement. Each new route must supply its own native
    /// observations and each brightness activation must still pass the existing writer probe.
    func setReplacement(_ part: HUDPart, enabled: Bool) {
        guard isRunning, part != .keyboard else { return }
        var guides = calibration.active
        if enabled {
            guard settings.showsSystemLevels, isListening, !isPaused,
                  context.permissionStatus(.accessibility) == .granted, context.permissionStatus(.inputMonitoring) == .granted,
                  let guide = calibration.candidate(part, at: now()), !store.snapshot.failed.contains(part)
            else { return }
            if part == .volume {
                calibration.updateFeedback(feedbackOn())
                guard settings.showsVolume, !calibration.feedbackBlocked else { return }
            } else {
                guard settings.showsBrightness, parts.builtInDisplay() == guide.route.id,
                      host.activeDisplay() == guide.route.id, parts.loadBrightness() != nil else { return }
            }
            guides[part] = guide
        } else {
            guides[part] = nil
        }
        restartIfChanged(guides)
    }

    /// A changed set requires a fresh tap. A listen-only callback must never start writing
    /// while macOS is still handling the same keys.
    private func restartIfChanged(_ guides: [HUDPart: HUDGuide]) {
        guard guides != calibration.active else { return }
        let failures = store.snapshot.failed
        stop()
        calibration.apply(guides)
        let feedback = guides[.volume] == nil || feedbackOn()
        store.update {
            $0 = HUDSnapshot()
            $0.failed = failures
            $0.volumeFeedbackOn = feedback
        }
        start()
    }

    func removeUnavailableGuides(permissions: Bool) -> Bool {
        guard !calibration.active.isEmpty else { return false }
        let failed = store.snapshot.failed
        let wanted = calibration.active.filter { part, _ in
            guard settings.showsSystemLevels, permissions, !failed.contains(part) else { return false }
            return part == .volume ? settings.showsVolume && !feedbackOn() : settings.showsBrightness
        }
        guard wanted != calibration.active else { return false }
        restartIfChanged(wanted)
        return true
    }

    func didApply(_ presentation: HUDPresentation) {
        presenter.show(presentation)
        if presentation.part == .brightness, let value = presentation.level?.value, store.snapshot.lastKnown[.brightness]?.value == value {
            calibration.auditBrightness(value, owner: self)
        }
    }
}
