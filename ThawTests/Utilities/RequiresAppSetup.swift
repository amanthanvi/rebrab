//
//  RequiresAppSetup.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Testing

extension Trait where Self == ConditionTrait {
    /// For a test that reads state only the app's setup at launch gives the test host, such as its main menu. It is
    /// skipped under `TEST_RUNNER_XCODE_RUNNING_FOR_PREVIEWS=1`, whose Debug run skips that setup (DrawingAvailability,
    /// AppDelegate). A local run without the flag needs the menu bar session lock for AppKit setup.
    /// The Debug test host skips onboarding and the permission watcher (AGENTS.md).
    static var requiresAppSetup: Self {
        .enabled(if: !DrawingAvailability.isPreviewRun, "needs the app's setup; a run with TEST_RUNNER_XCODE_RUNNING_FOR_PREVIEWS=1 skips it")
    }
}
