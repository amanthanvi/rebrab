//
//  NotchSuiteController+UnderTheNotch.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import NotchCore
import NotchCoreUI
import SwiftUI

/// What the suite keeps for the "Under the notch" page.
struct UnderTheNotchState {
    /// The main display, whose bar the bar read covers; tests set it.
    var mainDisplayID: @MainActor () -> CGDirectDisplayID = { CGMainDisplayID() }
    /// The connected displays, whose answers the page's read copies; tests set them.
    var displays: @MainActor () -> Set<CGDirectDisplayID> = { Set(NSScreen.screens.map(\.displayID)) }
    /// The position store the page's read lists through; tests give their own.
    var store: @MainActor () -> MechanismPositionStore? = { NativeOverflowSignals.liveStore() }
    /// Whether the page's safe-mode marker is set.
    var isMarked = false
    /// Whether the page was offered at the last apply, so switching it off can close its tray.
    var wasOffered = false
    /// The display the page's read asked the presence to cover, until the page goes.
    var covering: CGDirectDisplayID?
    /// The items whose Move to Hidden is running, by canonical identifier: a second click meanwhile moves nothing.
    var moving: Set<String> = []
}

/// The app's glue for the "Under the notch" page (NS-SURF-019): it reads the folded listing, the reveal lock and the
/// pictures Rebrab already holds, and moves one item to Hidden when that hides it alone. It asks for no permission,
/// takes no picture and presses nothing (plan §2, §3).
extension NotchSuiteController {
    /// The page, after the modules' pages, while its switch is on and the build offers it. Only the main display's
    /// notch offers it (its availability), so the Floating Capsule's pill never lists it.
    var underTheNotchPage: NotchTrayPage? {
        guard settings.showsUnderTheNotch, registry.underTheNotch else { return nil }
        let main = underTheNotch.mainDisplayID
        return NotchTrayPage(
            id: UnderTheNotchRules.pageID,
            title: String(localized: "Under the notch"),
            systemImage: "menubar.arrow.up.rectangle",
            isAvailable: { surface, displayID in
                UnderTheNotchRules.isAvailable(surface: surface, displayID: displayID, mainDisplayID: main())
            },
            content: { [weak self] in
                AnyView(UnderTheNotchPageView(suite: self))
            }
        )
    }

    /// The main display, whose bar the bar read covers.
    func mainDisplayID() -> CGDirectDisplayID {
        underTheNotch.mainDisplayID()
    }

    // MARK: Reading

    /// What the page shows now. Read in the page's body, so the presence, the reveal lock (both locks and their grants)
    /// and the items it reads redraw an open page.
    func underTheNotchContent(displayID: CGDirectDisplayID?, read: UnderTheNotchRules.PageRead) -> UnderTheNotchRules.Content {
        guard let appState else { return .cantRead }
        return UnderTheNotchRules.content(Self.underTheNotchInputs(appState: appState, displayID: displayID, mainDisplayID: mainDisplayID(), read: read))
    }

    /// The page's inputs, read from the app. Once the page's own read has ended, the main display's matches, unnamed
    /// count and currency are that read's evidence for the main display (ReadEvidence), so a refresh of the answers or
    /// another display's listing can't turn a fold into "everything fits"; before it, the main display's listing.
    static func underTheNotchInputs(
        appState: AppState,
        displayID: CGDirectDisplayID?,
        mainDisplayID main: CGDirectDisplayID,
        read: UnderTheNotchRules.PageRead
    ) -> UnderTheNotchRules.Inputs {
        let presence = appState.nativeOverflowPresence
        let controller = appState.menuBarManager.sectionController
        let gate = appState.menuBarManager.revealGate
        // Read whole, so either lock, and either one's grant expiring, redraws the page.
        _ = (gate.lockedSections, gate.settingsRevision)
        let listing = presence.listings[main]
        let evidence = read.askedAt.flatMap { presence.read(on: main, since: $0) }
        let hasCurrentRead = evidence.map { !$0.failed && $0.covered } ?? false
        let hasFailedRead = evidence?.failed ?? false
        let isCurrent: Bool = if evidence != nil { hasCurrentRead } else if case .current? = listing { true } else { false }
        let reason: String? = controller.isHidingUnavailable
            ? (controller as? RebrabSectionController)?.hidingUnavailableReason
            ?? String(localized: "\(Constants.displayName) isn't controlling the menu bar right now.")
            : nil
        return UnderTheNotchRules.Inputs(
            hidingUnavailableReason: reason,
            displayID: displayID,
            mainDisplayID: main,
            isBarDrawn: underTheNotchBarDrawn(main),
            answer: presence.answer(on: main),
            hasCurrentRead: hasCurrentRead,
            hasFailedRead: hasFailedRead,
            isReadPending: read == .notAsked || presence.isListingPending(on: main)
                || (presence.isListing && !hasCurrentRead && !hasFailedRead),
            isReadUnavailable: read == .unavailable,
            isListingCurrent: isCurrent,
            matches: evidence?.matches ?? presence.matches(on: main),
            unnamed: evidence?.unnamed ?? listing?.unnamed ?? 0,
            visibleOrder: appState.itemManager.layoutListing()[.visible],
            isScreened: { gate.isScreened($0.uniqueIdentifier) }
        )
    }

    /// The page's own read as it opens, whatever the answer: the engine's answers as they stand (refreshAnswers, which
    /// makes the engine look at nothing), then one presence listing that covers the main display, and every listing
    /// after it until the page goes. Without the app or a position store there is no read: the page shows state 8.
    func requestUnderTheNotchRead() -> UnderTheNotchRules.PageRead {
        guard let appState, let store = underTheNotch.store() else {
            UnderTheNotchRules.log("no read: no position store")
            return .unavailable
        }
        let presence = appState.nativeOverflowPresence
        presence.refreshAnswers(displays: underTheNotch.displays(), controller: appState.menuBarManager.sectionController)
        let items = appState.itemManager.managedItems(for: .visible).filter { !$0.isControlItem }
        let main = mainDisplayID()
        if let covered = underTheNotch.covering, covered != main { presence.stopCovering(covered) }
        underTheNotch.covering = main
        return .asked(presence.listNow(covering: main, items: items, store: store))
    }

    /// Whether the rows may show Rebrab's pictures: Screen Recording already granted, read once per body. The app's
    /// observable grant isn't followed, since its poll stops once granted and never sees a revocation: a revocation takes
    /// the pictures away at the page's next recompute (a presence revision, the lock, the items), not at once.
    func underTheNotchPictureGranted() -> Bool {
        permissionStatus(.screenRecording) == .granted
    }

    /// The picture a row shows: Rebrab's in-memory picture only with the grant and only of an item whose look is
    /// classified stable. `image(for:)` captures nothing and writes nothing to disk; a hit moves the item up the cache's
    /// in-memory access order.
    func underTheNotchPicture(for item: MenuBarItem, granted: Bool) -> MenuBarItemGlyphCapture? {
        guard let appState, granted else { return nil }
        return appState.imageCache.image(for: item.tag, onlyIfStable: true)
    }

    /// Whether a row offers Move to Hidden now.
    func underTheNotchOffersMove(_ item: MenuBarItem) -> Bool {
        guard let appState else { return false }
        return UnderTheNotchRules.offersMove(Self.underTheNotchMoveFacts(for: item, appState: appState, mainDisplayID: mainDisplayID()))
    }

    /// What decides a row's Move to Hidden, read from the app.
    static func underTheNotchMoveFacts(for item: MenuBarItem, appState: AppState, mainDisplayID main: CGDirectDisplayID) -> UnderTheNotchRules.MoveFacts {
        // As Layout's Move to Hidden asks it (#180): the controller's record and every live item, by canonical identifier.
        let live = Set(appState.itemManager.managedItems.map(\.canonicalIdentifier))
        let record = appState.menuBarManager.sectionController.sectionAssignment
        return UnderTheNotchRules.MoveFacts(
            isCurrentKeyedMatch: appState.nativeOverflowPresence.keyedMatches(on: main)[item.canonicalIdentifier] != nil,
            isGrouped: MenuBarSearchItemActions.crossSectionGroupMembers(for: item, in: .visible, appState: appState) != nil,
            canAssign: MenuBarBackendProvider.current.canAssign(item, to: .hidden, experimentalSystemItemHiding: false),
            isBarDrawn: underTheNotchBarDrawn(main) != false,
            concealsAlone: HidingPlan.concealsAlone(item.canonicalIdentifier, record: record, live: live)
        )
    }

    /// The row's Move to Hidden, one at a time per item: a click while that item's move runs moves nothing.
    @discardableResult
    func moveUnderTheNotchItemToHidden(_ item: MenuBarItem, move: (@MainActor ([MenuBarItem]) -> Void)? = nil) async -> Bool {
        guard let appState else { return false }
        guard underTheNotch.moving.insert(item.canonicalIdentifier).inserted else {
            UnderTheNotchRules.log("move refused: one in flight")
            return false
        }
        defer { underTheNotch.moving.remove(item.canonicalIdentifier) }
        return await Self.moveUnderTheNotchItemToHidden(item, appState: appState, mainDisplayID: mainDisplayID(), move: move)
    }

    /// Moves the row's item to Hidden, if the move hides it alone. Every condition is checked again on a fresh read,
    /// then once more with the reveal lock, in the same main-actor turn as the move, so nothing can raise a dialog. The
    /// item moved is the one Visible holds after the read, found again by its canonical identifier.
    /// Returns whether it moved.
    @discardableResult
    static func moveUnderTheNotchItemToHidden(
        _ item: MenuBarItem,
        appState: AppState,
        mainDisplayID main: CGDirectDisplayID,
        move: (@MainActor ([MenuBarItem]) -> Void)? = nil
    ) async -> Bool {
        let keyed = appState.nativeOverflowPresence.keyedMatches(on: main)
        guard let key = keyed[item.canonicalIdentifier],
              UnderTheNotchRules.offersMove(underTheNotchMoveFacts(for: item, appState: appState, mainDisplayID: main))
        else {
            UnderTheNotchRules.log("move refused: not offered")
            return false
        }
        let still = await OutOfRoomWarning.stillFolded([item], keyed: [item.canonicalIdentifier: key], appState: appState)
        // From here to the move is one main-actor turn, on the item as Visible holds it now.
        guard let current = appState.itemManager.managedItems(for: .visible).first(where: { $0.canonicalIdentifier == item.canonicalIdentifier }) else {
            UnderTheNotchRules.log("move refused at the click: no longer Visible")
            return false
        }
        let gate = appState.menuBarManager.revealGate
        guard UnderTheNotchRules.mayMove(
            underTheNotchMoveFacts(for: current, appState: appState, mainDisplayID: main),
            stillFolded: still.contains { $0.canonicalIdentifier == current.canonicalIdentifier },
            isScreened: gate.isScreened(current.uniqueIdentifier),
            lockedSources: gate.lockedSources(ofMoving: [current.uniqueIdentifier])
        ) else {
            UnderTheNotchRules.log("move refused at the click")
            return false
        }
        (move ?? { MenuBarSearchItemActions.move($0, to: .hidden, appState: appState) })([current])
        UnderTheNotchRules.log("moved 1 item to Hidden")
        return true
    }

    /// Whether the system menu bar is drawn on a display (not auto-hidden or slid away); nil when it can't be told.
    /// Tests set it.
    static var underTheNotchBarDrawn: (CGDirectDisplayID) -> Bool? = { screen($0)?.isSystemMenuBarDrawn() }

    /// The screen of a display, if it's connected.
    static func screen(_ displayID: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { $0.displayID == displayID }
    }

    // MARK: Safe mode (plan §6)

    /// The shell's call marker for the page, held for as long as the page shows: a crash while it does strikes the
    /// shell, so two launches in a row keep the suite off.
    static let underTheNotchMarkerName = "underTheNotchDraw"

    func underTheNotchDidAppear() {
        guard !underTheNotch.isMarked else { return }
        underTheNotch.isMarked = true
        safeMode.callMarker(for: SafeModeLedger.shell, name: Self.underTheNotchMarkerName).start()
        UnderTheNotchRules.log("page shown")
    }

    /// The page went: it stops covering its display first, then the marker ends. Also run first as the suite stops,
    /// before termination's clearAll, so a clean stop never leaves the marker.
    func underTheNotchDidDisappear() {
        if let covered = underTheNotch.covering {
            underTheNotch.covering = nil
            appState?.nativeOverflowPresence.stopCovering(covered)
        }
        guard underTheNotch.isMarked else { return }
        underTheNotch.isMarked = false
        safeMode.callMarker(for: SafeModeLedger.shell, name: Self.underTheNotchMarkerName).end()
    }

    /// A unit's tray opened or closed: the tour hears of it, and the page's marker follows (underTheNotchIslandStateChanged).
    func trayStateChanged(on displayID: CGDirectDisplayID, isTrayOpen: Bool) {
        tour.islandState(on: displayID, isTrayOpen: isTrayOpen)
        underTheNotchIslandStateChanged(on: displayID, isTrayOpen: isTrayOpen)
    }

    /// The end of every apply: the tour follows the switch, and the page's switch may close its tray.
    func settingsApplied() {
        tour.suiteEnabled(isRunning)
        underTheNotchSettingChanged()
    }

    /// The marker follows the Island, whatever the main display is now: a tray open on the page begins it before the view
    /// draws, and a tray leaving open with no unit's tray on the page ends it, even if the page's view hasn't gone yet.
    /// A tab switch inside an open tray reaches no callback here: the view's appearing and going cover it.
    func underTheNotchIslandStateChanged(on _: CGDirectDisplayID, isTrayOpen: Bool) {
        guard let island else { return }
        let showsPage = island.screens().contains { island.openPage(on: $0.displayID) == UnderTheNotchRules.pageID }
        if showsPage {
            underTheNotchDidAppear()
        } else if !isTrayOpen {
            underTheNotchDidDisappear()
        }
    }

    // MARK: The switch (plan §6)

    /// Switching the page off with the main display's tray on it closes that tray, by display, wherever the pointer
    /// is. Otherwise the page is gone at the next open.
    func underTheNotchSettingChanged() {
        let offered = settings.showsUnderTheNotch && registry.underTheNotch
        defer { underTheNotch.wasOffered = offered }
        guard underTheNotch.wasOffered, !offered, let island else { return }
        let main = mainDisplayID()
        // By the main display's own Island screen: a nil screen would close every display's tray.
        guard island.openPage(on: main) == UnderTheNotchRules.pageID,
              let screen = island.screens().first(where: { $0.displayID == main })?.screen
        else { return }
        island.closeTray(on: screen)
    }
}

extension UnderTheNotchRules {
    /// Where the page's own lines go: counts and states only, never an item's name or identifiers. Tests set a sink.
    @MainActor static var logSink: (String) -> Void = { NotchSuiteController.diagLog.debug("under the notch: \($0)") }

    @MainActor static func log(_ line: String) {
        logSink(line)
    }
}
