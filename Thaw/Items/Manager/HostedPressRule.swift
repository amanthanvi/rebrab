//
//  HostedPressRule.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Darwin
import Foundation
import MenuBarControlCore
import MenuBarModel

/// When a Rebrab Bar click may press an item it can't see drawn (M2 S3). MenuBarAgent's hosted press names only the
/// app's process, and the owner's own press is matched by position, which a folded item shares with the app's other
/// folded items, so either could reach a sibling. A press needs positive identity: Rebrab knows no other item of the
/// item's process, and MenuBarAgent's last bar read draws at most one entry for it. For a folded item the read is
/// required: a cached inventory alone isn't enough, since a sibling missing from it would make the press look safe.
/// For another concealed item (hidden by the assertion, so the read can't show it) the read is checked when in hand.
@MainActor
enum HostedPressRule {
    private static let diagLog = DiagLog(category: "HostedPressRule")

    /// Whether a press can only reach item. read is MenuBarAgent's last bar read; without one, nothing is known when
    /// requireRead. `retainedSnapshots` counts only live snapshots naming the app's current process (never stale 30-day
    /// record keys, ownerless snapshots, or earlier PIDs).
    static func hasPositiveIdentity(
        _ item: MenuBarItem,
        among items: [MenuBarItem],
        retainedSnapshots: [MenuBarItem] = [],
        pid: (MenuBarItem) -> pid_t,
        read: MenuBarSnapshot?,
        requireRead: Bool = true
    ) -> Bool {
        if requireRead, read == nil {
            return false
        }
        return !PositiveItemIdentity.hasKnownSiblings(
            for: item,
            liveItems: items,
            retainedSnapshots: retainedSnapshots,
            pid: pid,
            lastRead: read
        )
    }

    /// Whether the hosted MenuBarAgent press may be used for item (hasPositiveIdentity); logs why not.
    static func mayPressHosted(
        _ item: MenuBarItem,
        among items: [MenuBarItem],
        retainedSnapshots: [MenuBarItem] = [],
        pid: (MenuBarItem) -> pid_t,
        read: MenuBarSnapshot?,
        requireRead: Bool
    ) -> Bool {
        guard hasPositiveIdentity(
            item,
            among: items,
            retainedSnapshots: retainedSnapshots,
            pid: pid,
            read: read,
            requireRead: requireRead
        ) else {
            diagLog.info("\(item.logString) not pressed through MenuBarAgent: it can't be told apart from its app's other items")
            return false
        }
        return true
    }

    /// Whether a folded item may be pressed at all, by its owner or by MenuBarAgent (hasPositiveIdentity); logs why not.
    static func mayPressFolded(
        _ item: MenuBarItem,
        among items: [MenuBarItem],
        retainedSnapshots: [MenuBarItem] = [],
        pid: (MenuBarItem) -> pid_t,
        read: MenuBarSnapshot?
    ) -> Bool {
        guard hasPositiveIdentity(
            item,
            among: items,
            retainedSnapshots: retainedSnapshots,
            pid: pid,
            read: read
        ) else {
            diagLog.info("\(item.logString) not pressed: macOS has folded it, and a press could reach another item of its app")
            return false
        }
        return true
    }

    /// What a Rebrab Bar tile adds to its tooltip for a folded item: no press reaches it on macOS 27
    /// (MenuBarItemManager.refusesFoldedClick), so it opens only from macOS's own menu.
    static func overflowMenuNote(for item: MenuBarItem, folded: Set<String>) -> String? {
        guard folded.contains(item.canonicalIdentifier) else { return nil }
        return overflowMenuNoteText
    }

    /// Where a folded item opens from, shared by the Rebrab Bar's tooltip and the notch's "Under the notch" page.
    static var overflowMenuNoteText: String {
        String(localized: "Open it from macOS's » menu")
    }
}

#if DEBUG
/// The presses a concealed click makes, which tests replace to record them.
enum ConcealedPress {
    /// The folded identifiers a click checks against; nil takes the presence's. Tests set it.
    @TaskLocal static var folded: Set<String>?
    @TaskLocal static var own: (@MainActor @Sendable (MenuBarItem) async -> Bool)?
    @TaskLocal static var hosted: (@MainActor @Sendable (pid_t) async -> Bool)?
    /// The in-place right-click menu (`InPlaceMenuOpener.showMenu`), given the item and the PID it's shown for; nil shows it.
    /// Tests set it.
    @TaskLocal static var showMenu: (@MainActor @Sendable (MenuBarItem, pid_t) async -> Bool)?
    /// The running processes of an app, as the click's owner lookup reads them; nil reads the running list. Tests set it.
    @TaskLocal static var runningPIDs: (@Sendable (String) -> [pid_t])?
    /// The fresh read of an item's own app that a no-process copy's or a host item's press is matched against
    /// (`exactPressTarget`); nil reads the app. Tests set it.
    @TaskLocal static var freshRead: (@MainActor @Sendable (MenuBarItem) async -> [MenuBarItem]?)?
    /// Told when a click is refused before any method, with why. Tests set it.
    @TaskLocal static var refused: (@MainActor @Sendable (String) -> Void)?
    /// Typed own-app press override for unit tests exercising terminal refusal/uncertain outcomes.
    @TaskLocal static var ownOutcome: (@MainActor @Sendable (MenuBarItem, PressAuthorization) async -> PressDispatchOutcome)?
    /// Typed hosted press override for unit tests exercising terminal refusal/uncertain outcomes.
    @TaskLocal static var hostedOutcome: (@MainActor @Sendable (pid_t, PressAuthorization) async -> PressDispatchOutcome)?
    /// Typed right-click menu override for unit tests.
    @TaskLocal static var showMenuOutcome: (@MainActor @Sendable (MenuBarItem, pid_t, PressAuthorization) async -> PressDispatchOutcome)?
    /// Captures interactive identity-unverified HUD text in unit tests instead of posting a live HUD.
    @TaskLocal static var identityNotice: (@MainActor @Sendable (String) -> Void)?
    /// Replaces `menuOpenMonitor.isAnyMenuOpen()` in unit tests so revocation can fire during the wait.
    @TaskLocal static var checkAnyMenuOpen: (@MainActor @Sendable () async -> Bool)?
    /// Replaces `MenuBarAXQueries.waitForDrawnStatusItem` in unit tests.
    @TaskLocal static var waitForDrawn: (@MainActor @Sendable (pid_t) async -> Bool)?
    /// Replaces `ownerMenuWindowIDs(_:)` in unit tests so in-place open reactions don't scan live macOS windows.
    @TaskLocal static var ownerMenuWindowIDs: (@MainActor @Sendable (MenuBarItem) -> Set<CGWindowID>)?
    /// Replaces display resolution in `activate(item:on:)` so tests can exercise the no-display return deterministically.
    @TaskLocal static var activationDisplay: (@MainActor @Sendable () -> CGDirectDisplayID?)?
    /// Replaces `Bridging.activeMenuBarDisplayID` in unit tests so both concealed-click display lookups
    /// read one controlled fixture instead of the live host display.
    @TaskLocal static var activeMenuBarDisplayID: (@Sendable () -> CGDirectDisplayID)?
    /// Replaces the manager's store for `learnedOpenMethods` with a scratch defaults suite in unit tests.
    @TaskLocal static var learnedOpenMethodsSuiteName: String?
    /// Whether an item's app is an Electron app; nil looks in the running app's bundle. Tests set it.
    @TaskLocal static var isElectron: (@Sendable (MenuBarItem) -> Bool)?
    /// Skips `waitForUserToPauseInput()` in headless tests driving `click(...)`.
    @TaskLocal static var skipInputPause = false
}
#endif
