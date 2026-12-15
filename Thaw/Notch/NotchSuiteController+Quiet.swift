//
//  NotchSuiteController+Quiet.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import NotchAudio
import NotchCore

extension NotchSuiteController {
    /// Follows the Focus filter's "Quiet the notch" while the suite runs.
    func startQuiet() {
        focusQuiet.onChange = { [weak self] quiet in self?.quietChanged(quiet) }
        focusQuiet.onStateChange = { [weak self] in self?.hudInputsChanged(.invalidate) }
        focusQuiet.start()
    }

    /// Arbitrates again: while quiet, only critical activities show.
    func quietChanged(_ quiet: Bool) {
        Self.diagLog.info("notch: the Focus \(quiet ? "quiets" : "no longer quiets") the notch")
        store.rearbitrate(inputs: arbitrationInputs)
        activitiesChanged()
    }
}
