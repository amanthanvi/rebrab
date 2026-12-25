//
//  ShouldRevealTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Testing
@testable import Thaw

@Suite("Whether a reveal has anything to do")
struct ShouldRevealTests {
    @Test("Show acts on a hidden section, or on one the Rebrab Bar shows while the bar still hides it, when the reveal must be on the bar")
    func shouldReveal() {
        #expect(MenuBarSection.shouldReveal(isHidden: true, forcingInline: false, isHiddenInline: true))
        #expect(MenuBarSection.shouldReveal(isHidden: false, forcingInline: true, isHiddenInline: true))
        #expect(!MenuBarSection.shouldReveal(isHidden: false, forcingInline: false, isHiddenInline: true))
        #expect(!MenuBarSection.shouldReveal(isHidden: false, forcingInline: true, isHiddenInline: false))
    }
}
