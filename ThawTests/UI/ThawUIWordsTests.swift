//
//  ThawUIWordsTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import Testing
@testable import Thaw
import ThawUI

/// What Thaw hands the shared package: its identity, its wiring, and the words that must keep today's catalog keys.
@MainActor
@Suite("ThawUI wiring")
struct ThawUIWordsTests {
    @Test("The HUD measures the menu bar the way the app does")
    func hudUsesTheAppsEstimate() throws {
        let screen = try #require(NSScreen.screens.first)
        // The app delegate sets this at launch, in the test host too.
        #expect(RebrabHUD.menuBarHeight(screen) == screen.getMenuBarHeightEstimate())
    }

    @Test("Interpolated words keep their catalog keys")
    func interpolatedKeys() {
        #expect(AppUIZoomStrings.thaw.level(125).key == "Zoom: %lld%%")
        #expect(ThawGradientPickerStrings.thaw.stopName(2).key == "Color stop %lld")
        #expect(AboutStrings.thaw.versionLabel("3", "1", "abc").key == "Version %@, build %@, commit %@")
    }

    @Test("Each release-notes callout has a distinct label")
    func namedCases() {
        let callouts = ChangelogDocument.Callout.Kind.allCases.map(\.localized.key)
        #expect(Set(callouts).count == callouts.count)
    }
}
