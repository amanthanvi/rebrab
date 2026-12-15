//
//  NowPlayingLimitTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Testing
import ThawModuleKit
@testable import WidgetsCore

/// The host cleans the track it writes for the Now playing step to the same length the module shows a long line at,
/// so a title the host kept is never cut again by the module.
@Suite("The Now playing report and a step's text agree on how long a title may be")
struct NowPlayingLimitTests {
    @Test("The report's longest field is the widgets' long limit")
    func sameLimit() {
        #expect(NowPlayingReport.maximumCharacters == WidgetText.longLimit)
    }
}
