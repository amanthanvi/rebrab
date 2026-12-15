//
//  HiddenBarGate.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation

/// Whether the order table may be written while macOS auto-hides the system menu bar (M2 S4's global hide, or the
/// user's own setting).
///
/// Seen live on 27.2 (2026-11-25): once the bar slides up
/// (its window at y = -height, off screen), MenuBarAgent's bar read lists no items at all, while the status item
/// windows still show the bar as it was. With an empty read nothing resolves and every item, an overflowed one
/// included, places as hidden, so a plan could treat an overflowed item as writable or spread past it. So the store
/// takes an empty read as no read (barSnapshot), and, since the reader may read another display's bar while the main
/// display's is hidden, also checks the main display's bar window. It fails closed: an explicit edit is refused once,
/// at its start (editing), with a reason Layout shows, and an automatic pass skips, to run on its next trigger. Waiting
/// for the bar would mean revealing it, which takes the pointer; Rebrab doesn't move the pointer for a write. A
/// rollback, which writes recorded values and reads no bar, is exempt (isExempt).
@MainActor
enum HiddenBarGate {
    enum Decision: Equatable {
        case write
        /// An explicit edit, told why.
        case refuse
        /// An automatic pass, which tries again later.
        case skip
    }

    /// The decision for a write while the bar on the display it changes is drawn (true), slid away (false), or
    /// can't be told (nil, which writes: the window server has to show the bar hidden, as isSystemMenuBarDrawn says).
    nonisolated static func decision(barDrawn: Bool?, isExplicit: Bool) -> Decision {
        guard barDrawn == false else { return .write }
        return isExplicit ? .refuse : .skip
    }

    /// Tests: whether the bar is drawn, in place of the mechanism's answer.
    @TaskLocal static var barDrawn: (@MainActor @Sendable () -> Bool?)?

    /// While set, the writer isn't held back: a rollback putting recorded values back (PermittedPositionStore.rollBack).
    @TaskLocal static var isExempt = false

    /// Whether the bar MenuBarAgent draws the table's items on is drawn now: the main display's, where the table's
    /// order is laid out (MenuBarMechanism.isSystemMenuBarDrawn), unless a test says otherwise (barDrawn).
    static func isBarDrawn(_ mechanism: MenuBarMechanism) -> Bool? {
        if let barDrawn { return barDrawn() }
        return mechanism.isSystemMenuBarDrawn
    }

    #if DEBUG
        /// Tests: the answer that asks no app, where it differs from barDrawn's (a full-screen answer not cached).
        @TaskLocal static var barDrawnWithoutAsking: (@MainActor @Sendable () -> Bool?)?
    #endif

    /// isBarDrawn without asking any app whether it is in full screen (NSScreen.isSystemMenuBarDrawnWithoutAsking).
    static func isBarDrawnWithoutAsking(_ mechanism: MenuBarMechanism) -> Bool? {
        #if DEBUG
            if let barDrawnWithoutAsking { return barDrawnWithoutAsking() }
        #endif
        if let barDrawn { return barDrawn() }
        return mechanism.isHidingAllowed ? NSScreen.screens.first?.isSystemMenuBarDrawnWithoutAsking() : nil
    }

    /// What Layout says when an explicit edit was refused.
    nonisolated static var refusal: LayoutBarFeedbackCenter.Refusal {
        LayoutBarFeedbackCenter.Refusal(
            title: String(
                localized: "Couldn’t change the menu bar order",
                comment: "Title shown when a Layout edit couldn't be written while the menu bar is hidden"
            ),
            message: String(
                localized: "The menu bar on your main display is hidden right now, so Rebrab can’t see where its items are. Turn off automatic hiding in System Settings › Menu Bar, or show the bar with Rebrab’s reveal shortcut, then try again.",
                comment: "Why a Layout edit couldn't be written: macOS has auto-hidden the menu bar"
            )
        )
    }
}

extension MenuBarMechanism {
    /// Whether the system menu bar is drawn on the main display, whose bar the order table's reader reads
    /// (HiddenBarGate): the window server's answer for a mechanism that may act on the live system, and nil (unknown,
    /// which writes) for a test's mechanism or under a test host, so no test reads the live screen.
    var isSystemMenuBarDrawn: Bool? {
        isHidingAllowed ? NSScreen.screens.first?.isSystemMenuBarDrawn() : nil
    }
}
