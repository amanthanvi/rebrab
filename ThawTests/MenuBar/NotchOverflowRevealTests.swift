//
//  NotchOverflowRevealTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// Inline reveals cannot fit overflow-ejected items beside the notch, so the Thaw Bar shows them; no setting opts out (#510).
@Suite("Notch overflow reveal", .windowsOffDesktop)
struct NotchOverflowRevealTests {
    @Test("Ejected items force the Rebrab Bar")
    func forcesBarWhenOverflowEnabledAndItemsEjected() {
        #expect(MenuBarSection.forcesThawBarForNotchOverflow(overflowEnabled: true, hasEjectedItems: true))
    }

    @Test("Nothing ejected does not force the Rebrab Bar")
    func doesNotForceBarWhenNothingIsEjected() {
        #expect(!MenuBarSection.forcesThawBarForNotchOverflow(overflowEnabled: true, hasEjectedItems: false))
    }

    /// Stale ejection bookkeeping must not keep forcing the bar after the user
    /// turns overflow off; the items are on their way back to visible.
    @Test("Overflow disabled does not force the Rebrab Bar")
    func doesNotForceBarWhenOverflowIsDisabled() {
        #expect(!MenuBarSection.forcesThawBarForNotchOverflow(overflowEnabled: false, hasEjectedItems: true))
    }

    @Test("A reveal that must be on the bar never opens the Rebrab Bar, even on a full bar")
    func forcedInlineStaysOnTheBar() {
        #expect(!MenuBarSection.presentsInRebrabBar(forcingInline: true, usesThawBar: true, overflowsInline: true))
        #expect(!MenuBarSection.presentsInRebrabBar(forcingInline: true, usesThawBar: false, overflowsInline: true))
    }

    @Test("Otherwise the Rebrab Bar opens when the display uses it or the items don't fit")
    func rebrabBarWhenUsedOrOverflowing() {
        #expect(MenuBarSection.presentsInRebrabBar(forcingInline: false, usesThawBar: true, overflowsInline: false))
        #expect(MenuBarSection.presentsInRebrabBar(forcingInline: false, usesThawBar: false, overflowsInline: true))
        #expect(!MenuBarSection.presentsInRebrabBar(forcingInline: false, usesThawBar: false, overflowsInline: false))
    }

    @Test("With the Rebrab Bar panel showing Hidden, a ⌘-drag's forced reveal closes it and shows the section on the bar")
    func commandDragRevealsInlineOverThePanel() {
        // The panel counts the section as shown (isHidden false); on the bar it is still hidden.
        #expect(MenuBarSection.shouldReveal(isHidden: false, forcingInline: true, isHiddenInline: true))
        #expect(!MenuBarSection.presentsInRebrabBar(forcingInline: true, usesThawBar: true, overflowsInline: false))
    }

    @Test("Show acts on a hidden section, or on one the Rebrab Bar shows while the bar still hides it, when the reveal must be on the bar")
    func shouldReveal() {
        #expect(MenuBarSection.shouldReveal(isHidden: true, forcingInline: false, isHiddenInline: true))
        #expect(MenuBarSection.shouldReveal(isHidden: false, forcingInline: true, isHiddenInline: true))
        #expect(!MenuBarSection.shouldReveal(isHidden: false, forcingInline: false, isHiddenInline: true))
        #expect(!MenuBarSection.shouldReveal(isHidden: false, forcingInline: true, isHiddenInline: false))
    }
}
