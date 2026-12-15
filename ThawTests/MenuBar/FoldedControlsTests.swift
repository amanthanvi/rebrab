//
//  FoldedControlsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

/// #126: on a full bar macOS can fold Rebrab's own controls (the icon and the Hidden divider) into its overflow. An app whose
/// items are all folded has no Accessibility extras bar, so the walk lists none of them, the item manager finds no visible
/// control item and keeps the last cache, and an empty cache is what the startup settling waits on.
@MainActor
@Suite("Rebrab's own controls folded into macOS's overflow")
struct FoldedControlsTests {
    /// A store of each test's own for its manager, so what it saves never reaches Rebrab's defaults or another
    /// test's (#217).
    private let suites = ScratchSuites(prefix: "FoldedControls")

    private let pid = ProcessInfo.processInfo.processIdentifier

    /// What a full bar's walk returns: the user's items, and no Rebrab icon.
    private func walk(count: Int = 21) -> [MenuBarItem] {
        (0 ..< count).map { index in
            MenuBarItem(
                tag: MenuBarItemTag(namespace: .string("com.example.app\(index)"), title: "Item", instanceIndex: 0),
                windowID: CGWindowID(1000 + index), ownerPID: 100, sourcePID: pid_t(200 + index),
                bounds: CGRect(x: 1000 + CGFloat(index) * 30, y: 0, width: 24, height: 24), title: "Item", isOnScreen: true
            )
        }
    }

    private func entry(_ identifier: String, x: CGFloat, width: CGFloat = 22) -> DrawnItem {
        DrawnItem(kind: .statusItem, frame: CGRect(x: x, y: 0, width: width, height: 24), ownerPID: pid, identifier: identifier)
    }

    /// MenuBarAgent's window on a full notched bar: the chevron, items right of it, and `own` wherever the test puts them.
    private func bar(own: [DrawnItem]) -> MenuBarSnapshot {
        let chevron = DrawnItem(kind: .overflowIndicator, frame: CGRect(x: 979, y: 1, width: 18, height: 30), ownerPID: 1, identifier: "menu-bar-overflow-indicator")
        let others = (0 ..< 5).map { DrawnItem(kind: .statusItem, frame: CGRect(x: 1040 + CGFloat($0) * 40, y: 0, width: 24, height: 24), ownerPID: Int32(300 + $0)) }
        return MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: own + [chevron] + others)
    }

    @Test("The bar read tells folded controls from startup (nothing of ours listed yet) and from a drawn icon")
    func theReaderSeesFoldedControls() {
        let icon = "Thaw.ControlItem.Visible", divider = "Thaw.ControlItem.Hidden"
        // Both controls left of the chevron, as the #76 sessions' bar read showed them.
        #expect(MechanismPositionStore.ownControlsFolded(in: bar(own: [entry(divider, x: 700, width: 3), entry(icon, x: 720)]), pid: pid))
        // Startup: MenuBarAgent lists none of ours yet.
        #expect(!MechanismPositionStore.ownControlsFolded(in: bar(own: []), pid: pid))
        // The icon is drawn right of the chevron; only the divider is folded.
        #expect(!MechanismPositionStore.ownControlsFolded(in: bar(own: [entry(divider, x: 700, width: 3), entry(icon, x: 1010)]), pid: pid))
        // Another process's entry with our names is not ours.
        #expect(!MechanismPositionStore.ownControlsFolded(in: bar(own: [DrawnItem(kind: .statusItem, frame: CGRect(x: 700, y: 0, width: 22, height: 24), ownerPID: pid + 1, identifier: icon)]), pid: pid))
    }

    @Test("A scan with no Rebrab icon that is only the startup waits for the agent; the same scan with the controls folded publishes")
    func foldedControlsDoNotBlockThePublication() {
        let backend = RebrabMenuBarBackend()
        let scan = walk()
        // Not registered yet: nothing to publish from, as at startup.
        #expect(!backend.canSynthesizeControlItems(snapshotItems: scan, withoutIcon: false))
        #expect(backend.shouldRetainLastGoodCache(snapshotItems: scan, previousCachedItems: scan))
        // Registered and folded: a steady state. The sections are assignments, so the scan publishes, and the dividers are
        // the synthesized pair (CacheDividers) whether or not the icon is on the bar.
        #expect(backend.canSynthesizeControlItems(snapshotItems: scan, withoutIcon: true))
        // Nor is a later scan, with the first published, a transient miss to keep the old cache for: it would never update.
        #expect(!backend.shouldRetainLastGoodCache(snapshotItems: scan, previousCachedItems: scan, withoutIcon: true))
    }

    /// The scan a full bar's walk returns, plus MenuBarAgent's own items (the Clock), which is what settling's host check wants.
    private func scanWithHost() -> [MenuBarItem] {
        walk() + [MenuBarItem(
            tag: MenuBarItemTag(namespace: .menuBarAgent, title: "com.apple.menuextra.clock", instanceIndex: 0),
            windowID: 5000, ownerPID: 1, sourcePID: nil,
            bounds: CGRect(x: 1650, y: 0, width: 70, height: 24), title: "Clock", isOnScreen: true
        )]
    }

    @Test("Settling ends on its host check once the folded controls let the first scan publish, not on the 60 s fallback")
    func settlingEndsOnTheHost() {
        let manager = MenuBarItemManager(defaultsStore: suites.store())
        let backend = RebrabMenuBarBackend()
        let scan = scanWithHost()
        func polls(publishes: Bool) -> Int? {
            var cache = MenuBarItemCache(displayID: nil)
            if publishes { cache[.visible] = scan }
            var streak = BarSettling.Streak()
            for poll in 1 ... 40 {
                let sample = BarSettling.Sample(
                    managedCount: cache.managedItems.count, unresolvedPIDs: 0, hostReady: manager.menuBarHostItemsReady(in: cache),
                    bundleIDs: [], readGeneration: UInt64(poll), readComplete: true
                )
                if BarSettling.verdict(for: sample, expecting: nil, minimumElapsed: true, barQuiet: true, streak: &streak) == .settled { return poll }
            }
            return nil
        }
        // Today's loop: the guard keeps the cache empty, and an empty cache has no host item to settle on.
        #expect(polls(publishes: backend.canSynthesizeControlItems(snapshotItems: scan, withoutIcon: false)) == nil)
        // With the controls seen folded the cache publishes and settling needs only its own stable polls.
        let settled = polls(publishes: backend.canSynthesizeControlItems(snapshotItems: scan, withoutIcon: true))
        #expect(settled != nil && settled ?? 99 <= 5)
    }

    @Test("The placement waits for settling to end, as on a normal launch; the log says each state once")
    func placementTimingAndLog() {
        #expect(!ControlRegistration.folded.controlsMissing(isSettling: true))
        #expect(ControlRegistration.folded.controlsMissing(isSettling: false))
        #expect(!ControlRegistration.listed.controlsMissing(isSettling: false))
        #expect(!ControlRegistration.unregistered.controlsMissing(isSettling: true), "as today: not during startup settling")
        #expect(ControlRegistration.unregistered.controlsMissing(isSettling: false))
        // A hundred scans of a folded icon log one line; going back and folding again logs the change each time.
        var previous: String?
        var lines: [String] = []
        let states: [(ControlRegistration, Bool)] = [(.listed, true)] + Array(repeating: (.folded, true), count: 100) + Array(repeating: (.folded, false), count: 100) + [(.listed, false), (.folded, false)]
        for (state, settling) in states {
            let change = ControlRegistration.logChange(previous: previous, state: state, isSettling: settling)
            previous = change.key
            if let line = change.line { lines.append(line.text) }
        }
        #expect(lines.count == 3, "folded once, listed again once, folded again once: \(lines)")
        #expect(lines[0].contains("folded it into its overflow") && !lines[0].contains("Hidden"))
        // Not registered yet: one line while settling, one more (a warning that names the icon) when it outlasts it.
        var unregistered: [(isWarning: Bool, text: String)] = []
        previous = nil
        for settling in Array(repeating: true, count: 50) + Array(repeating: false, count: 50) {
            let change = ControlRegistration.logChange(previous: previous, state: .unregistered, isSettling: settling)
            previous = change.key
            if let line = change.line { unregistered.append(line) }
        }
        #expect(unregistered.map(\.isWarning) == [false, true])
        #expect(unregistered[1].text.contains("Thaw.ControlItem.Visible"))
    }

    @Test("With nothing of ours in MenuBarAgent's window the scan still waits, and the caption is for a published cache only")
    func notRegisteredStillWaits() {
        let backend = RebrabMenuBarBackend()
        #expect(!backend.canSynthesizeControlItems(snapshotItems: walk(), withoutIcon: MechanismPositionStore.ownControlsFolded(in: bar(own: []), pid: pid)))
        #expect(OutOfRoomWarning.isIconFolded(registration: .folded))
        // Not registered after settling, with a last-good cache retained (MenuBarAgent restarted): the icon isn't folded.
        #expect(!OutOfRoomWarning.isIconFolded(registration: .unregistered))
        #expect(!OutOfRoomWarning.isIconFolded(registration: .listed), "clears once the icon is back")
        #expect(!OutOfRoomWarning.isIconFolded(registration: nil))
        // The state the manager publishes follows the scans, and the placement's flag keeps its own meaning.
        let manager = MenuBarItemManager(defaultsStore: suites.store())
        manager.noteControlRegistration(.folded)
        #expect(manager.controlRegistration == .folded && !manager.areControlItemsMissing)
        manager.noteControlRegistration(.unregistered)
        #expect(manager.controlRegistration == .unregistered)
        manager.noteControlRegistration(.listed)
        #expect(manager.controlRegistration == .listed)
    }

    // MARK: A bar with no room: the icon is never registered (#126, the first-time state)

    @Test("Settling over with nothing published and the icon unregistered publishes without it; during settling, or with a cache to keep, it waits")
    func absentIconPublishesOnlyTheFirstTime() {
        func state(settling: Bool, cached: Bool, wasAbsent: Bool = false, listed: Bool = false, folded: Bool = false) -> ControlRegistration {
            ControlRegistration.resolve(iconListed: listed, folded: folded, isSettling: settling, hasPublishedCache: cached, wasAbsent: wasAbsent)
        }
        #expect(state(settling: true, cached: false) == .unregistered, "startup settling keeps waiting")
        #expect(state(settling: false, cached: false) == .absent, "the first publication, which nothing else will make")
        #expect(state(settling: false, cached: true) == .unregistered, "a cache exists: MenuBarAgent restarted, a transient miss to retain for")
        #expect(state(settling: true, cached: true) == .unregistered)
        #expect(state(settling: false, cached: true, wasAbsent: true) == .absent, "keeps publishing, or the first cache would go stale")
        #expect(state(settling: false, cached: false, folded: true) == .folded && state(settling: true, cached: false, folded: true) == .folded)
        #expect(state(settling: false, cached: false, wasAbsent: true, listed: true) == .listed, "the icon registered: back to normal")
        #expect(ControlRegistration.absent.publishesWithoutIcon && ControlRegistration.folded.publishesWithoutIcon)
        #expect(!ControlRegistration.unregistered.publishesWithoutIcon && !ControlRegistration.listed.publishesWithoutIcon)
        let backend = RebrabMenuBarBackend()
        let scan = walk()
        #expect(backend.canSynthesizeControlItems(snapshotItems: scan, withoutIcon: ControlRegistration.absent.publishesWithoutIcon))
        #expect(!backend.canSynthesizeControlItems(snapshotItems: scan, withoutIcon: ControlRegistration.unregistered.publishesWithoutIcon))
        #expect(!backend.shouldRetainLastGoodCache(snapshotItems: scan, previousCachedItems: scan, withoutIcon: true), "the next scan isn't a miss to retain for")
        #expect(backend.shouldRetainLastGoodCache(snapshotItems: scan, previousCachedItems: scan, withoutIcon: false), "a MenuBarAgent restart is")
    }

    @Test("A launch on a full bar: waits during settling, publishes once it ends, stays published, and settling doesn't wait on the 60 s")
    func fullBarLaunch() {
        let manager = MenuBarItemManager(defaultsStore: suites.store())
        var registration: ControlRegistration?
        var published = false
        var log: [String] = []
        var previous: String?
        // Scans: 50 during settling, then 50 after (the fallback ended it), the icon never registered.
        for scan in 0 ..< 100 {
            let settling = scan < 50
            let state = ControlRegistration.resolve(iconListed: false, folded: false, isSettling: settling, hasPublishedCache: published, wasAbsent: registration == .absent)
            registration = state
            if state.publishesWithoutIcon { published = true }
            let change = ControlRegistration.logChange(previous: previous, state: state, isSettling: settling)
            previous = change.key
            if let line = change.line { log.append(line.text) }
            #expect(published == !settling, "scan \(scan)")
            #expect(state.controlsMissing(isSettling: settling) == !settling)
        }
        #expect(log.count == 2 && log[1].contains("never registered") && log[1].contains("Thaw.ControlItem.Visible"), "\(log)")
        manager.noteControlRegistration(.absent)
        #expect(manager.controlRegistration == .absent)
    }

    @Test("The notice, the onboarding note and the reopen follow the icon being absent or folded, and say nothing otherwise")
    func noticesFollowTheState() {
        #expect(OutOfRoomWarning.isIconAbsent(registration: .absent) && !OutOfRoomWarning.isIconAbsent(registration: .folded))
        #expect(!OutOfRoomWarning.isIconAbsent(registration: .unregistered), "a transient miss isn't absent")
        #expect(!OutOfRoomWarning.isIconAbsent(registration: .listed), "clears once the icon is back")
        #expect(OnboardingDoneView.iconNote(for: .absent) != nil && OnboardingDoneView.iconNote(for: .folded) != nil)
        #expect(OnboardingDoneView.iconNote(for: .listed) == nil && OnboardingDoneView.iconNote(for: .unregistered) == nil && OnboardingDoneView.iconNote(for: nil) == nil)
        #expect(AppDelegate.reopensOnLayout(registration: .absent, simpleMode: false))
        #expect(AppDelegate.reopensOnLayout(registration: .folded, simpleMode: false))
        #expect(!AppDelegate.reopensOnLayout(registration: .absent, simpleMode: true), "Simple Mode's page carries the notice")
        #expect(!AppDelegate.reopensOnLayout(registration: .listed, simpleMode: false))
    }
}
