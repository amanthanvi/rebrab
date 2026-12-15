//
//  OffDesktopPresenterTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Testing
@testable import Thaw

/// What `.windowsOffDesktop` binds for the app's own panels: a confirmation capsule shown in a test is up where nothing
/// can be seen, and takes no keys.
@MainActor
@Suite("A confirmation capsule in a test stays off the desktop", .serialized, .windowsOffDesktop)
struct OffDesktopPresenterTests {
    @Test("The capsule is up, treated and not key")
    func capsuleIsTreated() async throws {
        let slot = RebrabHUD.Slot()
        // No real VoiceOver announcement from a test.
        let announce = RebrabHUD.announce
        RebrabHUD.announce = { _ in }
        defer {
            RebrabHUD.$slotForTesting.withValue(slot) { RebrabHUD.dismiss() }
            RebrabHUD.announce = announce
        }
        RebrabHUD.$slotForTesting.withValue(slot) {
            RebrabHUD.show(text: "Done", displayDuration: .seconds(30))
        }
        let panel = try #require(slot.panel, "the capsule was shown")
        try #require(panel.isVisible, "and it is up")
        #expect(OffDesktop.isInvisible(panel), "where nothing can be seen")
        #expect(!panel.isKeyWindow)
    }
}
