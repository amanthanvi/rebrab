//
//  MenuBarSectionLayout+Overflow.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControlCore

// Pure presentation decisions for sections, kept apart from MenuBarSection.swift,
// which needs a live ControlItem, AppState and NSScreen. New decision logic
// belongs here. Covered by NotchOverflowRevealTests.

extension MenuBarSection {
    /// Whether a reveal uses the Rebrab Bar whatever room it could make: the display's own setting, or the notch-overflow
    /// rule. A fit with room overrides only macOS's overflow, never these (#132 r2 item 13, r3).
    static nonisolated func revealPrefersRebrabBar(displaySetting: Bool, notchOverflowForced: Bool) -> Bool {
        displaySetting || notchOverflowForced
    }

    /// Whether notch overflow forces the Thaw Bar on a display whose Thaw Bar
    /// setting is off, since ejected items cannot fit inline beside the notch.
    /// No setting turns this off (#510). The overflow-enabled gate stops stale
    /// ejection state forcing the bar while overflow is off.
    static nonisolated func forcesThawBarForNotchOverflow(overflowEnabled: Bool, hasEjectedItems: Bool) -> Bool {
        overflowEnabled && hasEjectedItems
    }

    /// Whether a reveal opens the Rebrab Bar panel instead of showing the section on the menu bar: when
    /// the display uses the Rebrab Bar, or the items wouldn't fit beside the notch, unless the reveal
    /// has to be on the bar itself.
    static nonisolated func presentsInRebrabBar(forcingInline: Bool, usesThawBar: Bool, overflowsInline: Bool) -> Bool {
        !forcingInline && (usesThawBar || overflowsInline)
    }

    /// Whether show has anything to do: the section is hidden, or the reveal must be on the bar and the
    /// section is still hidden there, as it is while the Rebrab Bar panel shows it.
    static nonisolated func shouldReveal(isHidden: Bool, forcingInline: Bool, isHiddenInline: Bool) -> Bool {
        isHidden || (forcingInline && isHiddenInline)
    }
}

/// What a reveal's presentation is decided from, read from cached state (MenuBarSection.revealFit; #132 round 1, item 1).
nonisolated struct RevealFit: Equatable, Sendable {
    /// The display's own setting: use the Rebrab Bar for the revealed section.
    var prefersRebrabBar = false
    /// Automatic opening is on and macOS's overflow is active on this display.
    var automaticRebrabBar = false
    /// No reliable inline target on an overflowing display, even with automatic opening off.
    var requiresOverflowFallback = false
    /// The width of the items the reveal shows, and what room would free of it.
    var total: CGFloat = 0
    var freed: CGFloat = 0
    /// The cached free width, nil when unknown, and the cached overflow answer, read only then.
    var available: CGFloat?
    var answer: NativeOverflow.State?
}

extension MenuBarSection {
    /// Whether a reveal overflows inline, with the width room would free (Opus, #132 round 1, item 1).
    static nonisolated func overflowsWithRoom(
        name: Name, forcingInline: Bool, total: CGFloat, freed: CGFloat, overflows: (CGFloat) -> Bool
    ) -> Bool {
        guard name != .alwaysHidden, !forcingInline, freed > 0 else { return overflows(total) }
        return overflows(max(0, total - freed))
    }

    /// A known fit with room overrides automatic opening alone. A forced inline operation always stays inline.
    static nonisolated func presentsInRebrabBar(_ fit: RevealFit, name: Name, forcingInline: Bool) -> Bool {
        let overflows = overflowsWithRoom(name: name, forcingInline: forcingInline, total: fit.total, freed: fit.freed) {
            MenuBarCapacitySnapshot.revealOverflows(totalItemsWidth: $0, availableWidth: fit.available, answer: fit.answer)
        }
        let fitsWithRoom = name != .alwaysHidden && !forcingInline && fit.freed > 0
            && fit.available.map { max(0, fit.total - fit.freed) <= $0 } == true
        let usesThawBar = fit.prefersRebrabBar || (fit.automaticRebrabBar && !fitsWithRoom)
        return presentsInRebrabBar(forcingInline: forcingInline, usesThawBar: usesThawBar, overflowsInline: fit.requiresOverflowFallback || overflows)
    }
}

/// The cached capacity a reveal is decided from (MenuBarSection.revealCapacity).
nonisolated struct RevealCapacity: Equatable, Sendable {
    var available: CGFloat?
    var answer: NativeOverflow.State?
    var nativeOverflow = false

    /// An empty section can't expose folded items inline. Nor can another display's cache prove a fit here.
    func fit(prefersBar: Bool, automatic: Bool, hasInlineItems: Bool) -> RevealFit {
        RevealFit(
            prefersRebrabBar: prefersBar,
            automaticRebrabBar: !prefersBar && nativeOverflow && automatic,
            requiresOverflowFallback: nativeOverflow && (available == nil || !hasInlineItems),
            available: available,
            answer: answer
        )
    }
}

#if DEBUG
    /// Tests of show() (MenuBarSectionShowTests): a known capacity, and the Rebrab Bar's opening observed rather than drawn.
    extension MenuBarSection {
        @TaskLocal static var capacityForTesting: RevealCapacity?
        @TaskLocal static var rebrabBarForTesting: (@MainActor @Sendable (Name) -> Void)?
    }
#endif
