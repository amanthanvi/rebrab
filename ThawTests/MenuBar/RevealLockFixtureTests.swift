//
//  RevealLockFixtureTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// `RevealLockFixture.gate` keeps the script it was given. Before it did, a script made inline was released at once
/// (`RevealLockScript.evaluator` holds it weakly), so every prompt on that gate refused without asking, and an arm that
/// needed a grant passed without reaching its check (#424's review: the proxy-press early-return arms).
@MainActor
@Suite("The reveal-lock fixture keeps the script its gate asks")
struct RevealLockFixtureTests {
    @Test("A gate built on an inline script asks that script, and its answer unlocks")
    func inlineScriptIsKept() async throws {
        let gate = try RevealLockFixture.gate(RevealLockScript(), RevealLockClock(), RevealLockFixture.defaults(), locking: [.hidden])
        #expect(gate.isLocked(.hidden))
        #expect(await gate.unlock([.hidden]), "the kept script answers, and its default answer grants")
        #expect(!gate.isLocked(.hidden))
    }
}
