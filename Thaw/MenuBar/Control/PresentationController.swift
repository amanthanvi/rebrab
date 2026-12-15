//
//  PresentationController.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

// Rebrab's own presentation of the system menu bar and its item spotlight (M2 S4). It uses two undocumented calls, the global
// preference `_HIHideMenuBar` and the notification that applies it, and reads the window server's menu bar windows and the
// current Space (CGS): all four are in ADR 0014's register with their fallbacks. docs/MENUBAR_CONTROL_BOUNDARY.md lists the
// seams, their callers and what is and isn't available.

/// The system menu bar's presentation, spotlighting and item sessions.
///
/// - Spotlight: an overlay window over the real item's frame, found by the item's identity among the items drawn now. While it is
///   up it is judged again at hiding changes and about every half second, so it never stays over an item that is gone.
/// - Presentation: global only. See `SystemMenuBarAutohide.swift` for the system preference.
/// - Item sessions: not available.
@MainActor
final class PresentationController: MenuBarPresentationControlling, MenuBarItemSpotlighting, MenuBarItemSessionTracking {
    /// The items drawn on a menu bar now, by identity, with the frames MenuBarAgent's bar read gives them, or nil when the bar
    /// can't be read. Set by the app once it has an item list. The bar's walk runs off the main actor, so it is async.
    var drawnItems: (@MainActor () async -> [(identifier: String, frame: CGRect)]?)?

    /// Whether a menu bar menu is open, nil before the app sets it. A hide isn't judged while one is: the pointer in a menu
    /// keeps the bar down.
    var isMenuOpen: (@MainActor () async -> Bool)?

    /// Each display's menu bar band, in the items' coordinates.
    var menuBarBands: @MainActor () -> [CGRect] = PresentationController.screenMenuBarBands

    private let overlay: any SpotlightOutlining
    /// The item the overlay is outlining, so only the item that lit it can put it out.
    private var spotlightedID: String?
    private var spotlightWatchers: [Task<Void, Never>] = []
    /// Counts requests to light or put out an outline, so one that was overtaken while it read the bar shows nothing. Putting out an outline is a request too.
    private var spotlightRequest = 0
    /// Counts the judgements of a lit outline, so a slower one that finishes after a newer one is not applied.
    private var refreshGeneration = 0
    /// Consecutive judgements that found no bar read at all. One is let go (a read can miss); a second clears the outline.
    private var missedReads = 0
    /// How often a lit outline is judged again, with nothing else to say it moved.
    private let spotlightInterval: Duration

    private let store: any MenuBarAutohideStoring
    private let pointer: any PointerMoving
    private let visibility: any MenuBarVisibilityReading
    private let pause: @MainActor (Duration) async -> Void
    private var revealTask: Task<Bool, Never>?
    private static let diagLog = DiagLog(category: "PresentationController")
    private var loggedCannotPost = false
    /// Counts the choices, so a newer one supersedes an older one's check.
    private var checkGeneration = 0

    init(
        store: any MenuBarAutohideStoring = SystemMenuBarAutohideStore(),
        pointer: any PointerMoving = SystemPointerMover(),
        visibility: any MenuBarVisibilityReading = SystemMenuBarVisibility(),
        overlay: any SpotlightOutlining = MenuBarItemSpotlightOverlay(),
        spotlightInterval: Duration = .milliseconds(500),
        pause: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.spotlightInterval = spotlightInterval
        self.overlay = overlay
        self.store = store
        self.pointer = pointer
        self.visibility = visibility
        self.pause = pause
    }

    /// macOS has no public control that scopes the auto-hide to one Space, and Rebrab uses no private one. The
    /// Spaces page explains this limit, and the controller refuses per-Space requests.
    nonisolated static let supportsPerSpace = false

    /// How long the system is given to follow a change before it is told again, and before the change is called failed.
    static let followTime: Duration = .seconds(2)

    /// The global auto-hide setting can be written and the bar can be revealed.
    var isSupported: Bool {
        true
    }

    // MARK: Reveal

    /// Slides an auto-hidden bar down by moving the pointer up to the top edge and against it. It acts only on positive
    /// evidence that the bar is hidden on the pointer's display, so it does nothing where that display has no bar of its own or
    /// the bar can't be read. It stops as soon as the bar shows, and a later call replaces an earlier one. The pointer stays at
    /// the edge, so the bar goes away again once it is moved off. Returns whether the bar is shown at the end.
    func revealSystemMenuBar() async -> Bool {
        revealTask?.cancel()
        let task = Task { @MainActor [weak self] in await self?.runReveal() ?? false }
        revealTask = task
        return await task.value
    }

    private func runReveal() async -> Bool {
        // Shown: nothing to do, and the pointer isn't touched. Unknown (no bar window there, or no read): nothing is known
        // to be hidden, so nothing is moved either.
        switch visibility.isBarDrawnOnPointerDisplay() {
        case true?: return true
        case nil: return false
        case false?: break
        }
        guard canPostReveal(), let start = pointer.pointerAndDisplay() else { return false }
        let path = RevealGesture.path(from: start.pointer, in: start.display)
        guard let first = path.first else { return false }
        pointer.warp(to: first)
        for (index, point) in path.enumerated() {
            if Task.isCancelled { return false }
            pointer.postMove(to: point)
            try? await Task.sleep(for: .seconds(RevealGesture.interval))
            // Stop as soon as the bar is down; the check is cheap, but not needed for every step.
            if index.isMultiple(of: 4), visibility.isBarDrawnOnPointerDisplay() == true { return true }
        }
        guard !Task.isCancelled else { return false }
        // The bar slides down for a moment after the last move.
        await pause(.milliseconds(250))
        return !Task.isCancelled && visibility.isBarDrawnOnPointerDisplay() == true
    }

    /// Whether events may be posted. When they may not, says so in the log once: a hotkey pressed without Accessibility does
    /// nothing, and the log is where that shows.
    private func canPostReveal() -> Bool {
        if pointer.canPost { return true }
        if !loggedCannotPost {
            loggedCannotPost = true
            Self.diagLog.notice("Reveal needs Accessibility to move the pointer; nothing was moved")
        }
        return false
    }

    // MARK: Hide and show

    /// Hides or shows the bar on the desktop by writing macOS's own auto-hide setting, the one System Settings writes: "Always"
    /// or "On Desktop Only" when hidden, "In Full Screen Only" or "Never" when shown (only the desktop half; the full-screen half
    /// is the person's own choice). The change is the person's and stays after Rebrab quits. A preference that reads back as
    /// written can still leave the bar as it was, so about two seconds later the bar is looked at: if it didn't follow, the
    /// system is told once more, and if it still didn't, this reports false. A newer choice, or a change made in System
    /// Settings meanwhile, supersedes the check, which then reports nothing (true): the setting isn't what this call wrote.
    func setSystemMenuBarHidden(_ hidden: Bool) async -> Bool {
        checkGeneration += 1
        let mine = checkGeneration
        guard store.setHidesOnDesktop(hidden) else { return false }
        if await barFollows(hidden) != false { return true }
        await pause(Self.followTime)
        guard isCurrent(mine, wrote: hidden) else { return true }
        if await barFollows(hidden) != false { return true }
        store.notifyChanged()
        await pause(Self.followTime)
        guard isCurrent(mine, wrote: hidden) else { return true }
        return await barFollows(hidden) != false
    }

    /// Whether no newer choice was made since this call, and the stored value is still what it wrote.
    private func isCurrent(_ generation: Int, wrote hidden: Bool) -> Bool {
        generation == checkGeneration && store.hidesOnDesktop() == hidden
    }

    /// Whether the bar is as the setting says now: nil when that can't be judged. A full-screen Space hides the bar by its own
    /// rules, a display without a bar of its own or an unreadable list says nothing, and a hide with the pointer in the top
    /// band, or a menu bar menu open, is judged by nothing, since the pointer there keeps the bar down.
    private func barFollows(_ hidden: Bool) async -> Bool? {
        guard !visibility.isFullScreenSpaceOnJudgedDisplay() else { return nil }
        if hidden {
            if visibility.isPointerInTopBand() { return nil }
            if await isMenuOpen?() == true { return nil }
        }
        // Read last, after any wait: a bar that came or went while a menu was being asked about is the bar now.
        guard let drawn = visibility.isBarDrawnOnJudgedDisplay() else { return nil }
        return drawn != hidden
    }

    /// Hover reveal has no setting anywhere.
    func setSystemMenuBarAutoShowEnabled(_: Bool) async -> Bool {
        false
    }

    func setSystemMenuBarHidden(_: Bool, spaceID _: UInt64) async -> Bool {
        false
    }

    func setSystemMenuBarAutoShowDisabled(_: Bool, spaceID _: UInt64) async -> Bool {
        false
    }

    func setSystemMenuBarAutohideHeight(_: Double, spaceID _: UInt64) async -> Bool {
        false
    }

    func clearSystemMenuBarOverrides(forSpace _: UInt64) async -> Bool {
        false
    }

    /// "Treat desktop Spaces like full screen" has no setting of its own; hiding on the desktop is the nearest, and
    /// that is `setSystemMenuBarHidden`.
    func setFullScreenAppearanceOnUserSpace(_: Bool) async -> Bool {
        false
    }

    // MARK: Spotlight

    /// Whether the overlay has a list of items to find the real one in.
    var canSpotlight: Bool {
        drawnItems != nil
    }

    func setItemSpotlighted(_ spotlighted: Bool, forItemIdentifier identifier: String) async -> Bool {
        spotlightRequest += 1
        let request = spotlightRequest
        // Already lit for this item: the next tick, about half a second later, judges it. Reading again here could miss and
        // return false with the outline still up and nothing to put it out but the tick. It is still a request, so it
        // overtakes an older light of another item that is in flight.
        if spotlighted, spotlightedID == identifier { return true }
        guard spotlighted else {
            // Only the item that lit the overlay puts it out, so a late release from a tile the pointer left
            // never turns off the next tile's outline.
            if spotlightedID == identifier { clearSpotlight() }
            return true
        }
        let frame = await outlineFrame(for: identifier).frame
        // Overtaken while the bar was read: a later light or release has the say.
        guard request == spotlightRequest else { return false }
        guard let frame else {
            // Not drawn now (hidden, overflowed, stranded) or off every bar: the outline that was up stays the last one's.
            if spotlightedID != nil, spotlightedID != identifier { clearSpotlight() }
            return false
        }
        overlay.show(frame: frame)
        spotlightedID = identifier
        missedReads = 0
        watchSpotlight(identifier)
        return true
    }

    func clearSpotlight() {
        spotlightRequest += 1
        spotlightWatchers.forEach { $0.cancel() }
        spotlightWatchers = []
        spotlightedID = nil
        overlay.hide()
    }

    /// What a read of the bar says about an item.
    private struct Outline {
        /// The bar read's frame for the item, on a display's menu bar band, or nil.
        var frame: CGRect?
        /// Whether there was a bar read at all, as against a read that doesn't have the item.
        var hadRead: Bool
    }

    private func outlineFrame(for identifier: String) async -> Outline {
        guard let drawn = await drawnItems?(), let primary = NSScreen.screens.first?.frame.height else { return Outline(frame: nil, hadRead: false) }
        let frame = SpotlightGeometry.outlineFrame(forIdentifier: identifier, among: drawn, menuBarBands: menuBarBands(), primaryHeight: primary)
        return Outline(frame: frame, hadRead: true)
    }

    /// While an outline is up, and only then, judges it again: at each display or Space change, when hiding changes (the app
    /// calls `refreshSpotlight`), and about every half second, which covers the bar sliding away, an item overflowing or being
    /// concealed. The outline moves with its item and goes when the item is hidden, moved off the bar or quits. Nothing runs
    /// while no outline is up.
    private func watchSpotlight(_ identifier: String) {
        spotlightWatchers.forEach { $0.cancel() }
        let interval = spotlightInterval
        let ticks = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard let self, !Task.isCancelled, spotlightedID == identifier else { return }
                await refreshSpotlight()
            }
        }
        let displays = Task { @MainActor [weak self] in
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didChangeScreenParametersNotification) {
                guard let self, spotlightedID == identifier else { return }
                await refreshSpotlight()
            }
        }
        // A bar can be drawn in one Space and hidden in the next (a full-screen app), and the outline must not stay over it.
        let spaces = Task { @MainActor [weak self] in
            for await _ in NSWorkspace.shared.notificationCenter.notifications(named: NSWorkspace.activeSpaceDidChangeNotification) {
                guard let self, spotlightedID == identifier else { return }
                await refreshSpotlight()
            }
        }
        spotlightWatchers = [ticks, displays, spaces]
    }

    /// Moves the outline to where its item is now, or puts it out when the item is no longer on a bar. A bar read that says the
    /// item isn't there puts it out at once; a judgement with no bar read at all is let go once, since a read can miss, and
    /// puts it out the second time. Each judgement has its own generation, so a slow one that finishes after a newer one is
    /// dropped, and a light or release meanwhile has the say.
    func refreshSpotlight() async {
        guard let identifier = spotlightedID else { return }
        refreshGeneration += 1
        let generation = refreshGeneration
        let request = spotlightRequest
        let outline = await outlineFrame(for: identifier)
        guard generation == refreshGeneration, request == spotlightRequest, spotlightedID == identifier else { return }
        if let frame = outline.frame {
            missedReads = 0
            overlay.show(frame: frame)
        } else if outline.hadRead {
            clearSpotlight()
        } else {
            missedReads += 1
            if missedReads >= 2 { clearSpotlight() }
        }
    }

    /// Each display's menu bar, in AX coordinates: the display's bounds with the menu bar's height from the top.
    static func screenMenuBarBands() -> [CGRect] {
        NSScreen.screens.map { screen in
            let bounds = CGDisplayBounds(screen.displayID)
            return CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: screen.getMenuBarHeightEstimate())
        }
    }

    // MARK: Item sessions

    func startTracking(itemID _: String) async -> Bool {
        false
    }

    func stopTracking(itemID _: String) async -> Bool {
        false
    }

    func navigate(_: Int64) async -> Bool {
        false
    }
}
