//
//  AppState+NowPlayingFile.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension AppState {
    /// The notch suite's setup, with the Now Playing file wired around it (plan 4.3): the quit delete is attached before the
    /// suite can stop, and the file a killed or crashed run left is deleted before the suite or any module starts. Only the
    /// bootstrap calls it, so the launch delete runs nowhere else, after `SingleInstanceGuard.enforce()` and, by the
    /// reporter's own guard, never in a test host, where it could be a running app's file.
    func setUpNotchSuiteAndNowPlayingFile() {
        NowPlayingReporter.shared.attach(to: notchSuite)
        NowPlayingReporter.shared.launchDelete()
        notchSuite.performSetup(with: self)
    }
}
