//
//  TraitEntryFocusTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// What WindowsOffDesktopTrait says at a test's start about the host being frontmost, through its hooks.
@Suite("The trait's entry focus note")
struct TraitEntryFocusTests {
    @MainActor
    @Test("A run without the preview flag says nothing about a host found frontmost at the start; the keys are still given back")
    func noFoundAtTheStartWithoutTheFlag() async throws {
        final class Effects: @unchecked Sendable {
            var deactivations = 0
            var bodyRan = false
        }
        let effects = Effects()
        let ownPID = ProcessInfo.processInfo.processIdentifier
        var hooks = TripwireContext.hooks
        hooks.isPreviewRun = { false }
        hooks.frontmostPID = { ownPID }
        hooks.deactivate = { effects.deactivations += 1 }
        hooks.keyWindowClassName = { nil }
        hooks.visibleWindows = { [] }

        // Anything kept from outside a test belongs to its own witness: take it out first and hand it back after.
        var older: [String] = []
        WindowTripwire.drainPending { older.append($0) }
        defer { for text in older { Issue.record(Comment(rawValue: text)) } }

        // An issue recorded here (the "found at the start" note, or anything else) fails this witness.
        try await TripwireContext.$hooks.withValue(hooks) {
            try await WindowsOffDesktopTrait().provideScope(for: try #require(Test.current), testCase: nil) {
                effects.bodyRan = true
            }
        }
        #expect(effects.bodyRan)
        #expect(effects.deactivations == 2, "yielded at entry and at exit, with no note: \(effects.deactivations)")
    }
}
