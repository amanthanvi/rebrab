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
    /// AppDelegate), and runs everywhere else: in CI, and in a local run without the flag, which does the app's setup
    /// and so needs the menu bar session lock (AGENTS.md).
    static var requiresAppSetup: Self {
        .enabled(if: !DrawingAvailability.isPreviewRun, "needs the app's setup; a run with TEST_RUNNER_XCODE_RUNNING_FOR_PREVIEWS=1 skips it")
    }
}
