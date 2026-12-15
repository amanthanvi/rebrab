//
//  ItemClickModifiers.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics

/// The modifier keys a synthetic item click carries (QS-005), such as search's ⌥Return.
///
/// They ride only on the click's own mouse-down and mouse-up, as those events' flags. No modifier key-down or key-up is
/// posted and the global modifier state is never touched, so nothing can be left held. The empty set, the default for
/// every caller but search's activation, is the click as it always was: the flags cleared, whatever the user holds.
///
/// A click with modifiers is a real click or nothing: an Accessibility press can't carry flags, so the press-first and
/// learned-method attempts are skipped (`ConcealedItemOpenMethod.openAttempts`, `ClickAttemptPolicy.pressesFirst`), and
/// a refused click is never retried as a plain one, which would do the wrong action.
nonisolated struct ItemClickModifiers: OptionSet, Hashable, Sendable {
    let rawValue: Int

    static let option = ItemClickModifiers(rawValue: 1 << 0)

    /// Every member and its event flag. A new member must be added here, or its clicks would carry nothing for it
    /// (`ItemClickModifiersTests` checks that each member maps to its own flag).
    static let flagForMember: [(member: ItemClickModifiers, flag: CGEventFlags)] = [(.option, .maskAlternate)]

    /// The flags the click's events carry: exactly these modifiers, and nothing for the empty set.
    var eventFlags: CGEventFlags {
        Self.flagForMember.reduce(into: []) { flags, entry in
            if contains(entry.member) { flags.insert(entry.flag) }
        }
    }
}
