//
//  RequiresDrawing.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing

/// Whether this test run draws. A Debug test run with `TEST_RUNNER_XCODE_RUNNING_FOR_PREVIEWS=1` (the test host sees
/// `XCODE_RUNNING_FOR_PREVIEWS=1`, the flag AppDelegate checks) skips the app's setup, so a headless run doesn't take
/// over the live menu bar. In that run nothing is drawn: an offscreen bitmap stays blank, a hosted view reports no
/// layout and puts nothing in its accessibility tree, and SwiftUI never applies an update to it, so `onChange` and
/// `settle` wait out their timeouts.
nonisolated enum DrawingAvailability {
    static let isPreviewRun = ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
}

extension Trait where Self == ConditionTrait {
    /// For a test that needs real drawing: it reads a view's pixels or layout size (OffscreenRender), reads what a drawn
    /// view puts in its accessibility tree (OffscreenAccessibility), or waits for SwiftUI to update a hosted view
    /// (`onChange`, `settle`). It is skipped under `TEST_RUNNER_XCODE_RUNNING_FOR_PREVIEWS=1`, where it would only time
    /// out (DrawingAvailability), and runs everywhere else: in CI, and in a local run without the flag, which does the
    /// app's setup and so needs the menu bar session lock (AGENTS.md).
    static var requiresDrawing: Self {
        .enabled(if: !DrawingAvailability.isPreviewRun, "needs real drawing; a run with TEST_RUNNER_XCODE_RUNNING_FOR_PREVIEWS=1 draws nothing")
    }
}
