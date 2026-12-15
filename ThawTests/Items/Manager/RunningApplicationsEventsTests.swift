//
//  RunningApplicationsEventsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Combine
import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw
import ThawModuleKit

/// The item manager reads apps starting and quitting from the running list, since macOS posts no launch or quit notice
/// for a menu bar app (LSUIElement) (#210).
@MainActor
@Suite("Item manager: starts and quits from the running list")
struct RunningApplicationsEventsTests {
    /// A store of each test's own for its manager, so what it saves never reaches Rebrab's defaults or another
    /// test's (#217).
    private let suites = ScratchSuites(prefix: "RunningApplicationsEvents")

    private typealias Process = RunningApplicationsWatcher.Process

    private static let agent = SharedConstants.menuBarHostingBundleID

    /// A manager whose settles poll nothing: the real host would read the bar and prune the live position store. Its
    /// launches see no Standard assertion, rather than whatever the app's own hider holds (#231).
    private func makeManager() -> MenuBarItemManager {
        let manager = MenuBarItemManager(defaultsStore: suites.store())
        manager.barSettling.attach(.idle)
        manager.concealedLaunchBundleIDs = { [] }
        return manager
    }

    private func item(pid: pid_t, bundle: String, sourcePID: pid_t? = nil, width: CGFloat = 24, index: Int = 0) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string(bundle), title: "Item", instanceIndex: index),
            windowID: CGWindowID(pid) + CGWindowID(index), ownerPID: pid, sourcePID: sourcePID,
            bounds: CGRect(x: 100, y: 0, width: width, height: 24), title: "Item", isOnScreen: true
        )
    }

    // MARK: Quits

    @Test("A quit takes that process's items out of the cache at once, and leaves the rest")
    func quitPurgesItsItems() {
        let manager = makeManager()
        manager.itemCache[.visible] = [item(pid: 111, bundle: "com.example.menubar"), item(pid: 222, bundle: "com.example.other")]
        manager.itemCache[.hidden] = [item(pid: 111, bundle: "com.example.menubar")]
        let due = manager.runningApplicationsChanged(launched: [], quit: [Process(pid: 111, bundleIdentifier: "com.example.menubar")])
        #expect(manager.itemCache[.visible].map(\.ownerPID) == [222])
        #expect(manager.itemCache[.hidden].isEmpty)
        #expect(due == (launched: false, quit: true), "a debounced read follows")
    }

    @Test("A hosted item goes with the app that drew it, not with its host")
    func hostedItemFollowsItsSource() {
        let manager = makeManager()
        manager.itemCache[.visible] = [item(pid: 500, bundle: "com.example.hosted", sourcePID: 111)]
        manager.runningApplicationsChanged(launched: [], quit: [Process(pid: 500, bundleIdentifier: "com.example.host")])
        #expect(manager.itemCache[.visible].count == 1, "the host's quit leaves it")
        manager.runningApplicationsChanged(launched: [], quit: [Process(pid: 111, bundleIdentifier: "com.example.hosted")])
        #expect(manager.itemCache[.visible].isEmpty, "the app's quit takes it")
    }

    @Test("A second instance of the same app keeps its items")
    func secondInstanceSurvives() {
        let manager = makeManager()
        manager.itemCache[.visible] = [item(pid: 111, bundle: "com.example.menubar"), item(pid: 112, bundle: "com.example.menubar", index: 1)]
        manager.runningApplicationsChanged(launched: [], quit: [Process(pid: 111, bundleIdentifier: "com.example.menubar")])
        #expect(manager.itemCache[.visible].map(\.ownerPID) == [112])
    }

    @Test("An unrelated quit writes nothing: the not-shown streaks hold, and no read is due")
    func unrelatedQuitWritesNothing() {
        let manager = makeManager()
        manager.itemCache[.visible] = [item(pid: 111, bundle: "com.example.menubar", width: 0)]
        manager.advanceItemsNotShownOnBar(using: manager.itemCache[.visible])
        let tag = manager.itemCache[.visible][0].tag
        #expect(manager.notShownStreaks[tag] == 1)
        let due = manager.runningApplicationsChanged(
            launched: [], quit: [Process(pid: 999, bundleIdentifier: "com.example.helper")], isAppProcess: { _ in true }
        )
        #expect(manager.notShownStreaks[tag] == 1)
        #expect(manager.itemsNotShownOnBarTags.isEmpty)
        #expect(due == (launched: false, quit: false))
    }

    @Test("A quit whose process ID started again in the same change is a reused ID, and its items stay for the tick")
    func reusedPIDSkipsThePurge() {
        let manager = makeManager()
        manager.itemCache[.visible] = [item(pid: 111, bundle: "com.example.menubar")]
        let due = manager.runningApplicationsChanged(
            launched: [Process(pid: 111, bundleIdentifier: "com.example.newcomer")],
            quit: [Process(pid: 111, bundleIdentifier: "com.example.menubar")],
            isAppProcess: { _ in false }
        )
        #expect(manager.itemCache[.visible].count == 1)
        #expect(due == (launched: false, quit: false))
    }

    // MARK: Starts

    @Test("A tracked menu bar app's relaunch settles the bar; an untracked one doesn't")
    func launchSettlesForATrackedApp() {
        let manager = makeManager()
        manager.knownItemIdentifiers = ["com.example.menubar:Item-0"]
        let due = manager.runningApplicationsChanged(
            launched: [Process(pid: 333, bundleIdentifier: "com.example.menubar")], quit: [], isAppProcess: { _ in false }
        )
        #expect(manager.barSettling.expectedBundleIDs.contains("com.example.menubar"))
        #expect(due == (launched: true, quit: false), "tracked, so due even when not an app bundle")
        let other = makeManager()
        other.runningApplicationsChanged(launched: [Process(pid: 334, bundleIdentifier: "com.example.unrelated")], quit: [])
        #expect(!other.barSettling.expectedBundleIDs.contains("com.example.unrelated"))
    }

    @Test("Only a tracked app or an app bundle that isn't background-only makes a read due", arguments: [false, true])
    func onlyAppsMakeAReadDue(isApp: Bool) {
        let manager = makeManager()
        let helper = Process(pid: 444, bundleIdentifier: "com.example.helper")
        let started = manager.runningApplicationsChanged(launched: [helper], quit: [], isAppProcess: { _ in isApp })
        #expect(started == (launched: isApp, quit: false))
        let quit = manager.runningApplicationsChanged(launched: [], quit: [helper], isAppProcess: { _ in isApp })
        #expect(quit == (launched: false, quit: false), "an untracked quit that purged nothing")
    }

    @Test("MenuBarAgent's restart is left to the control session: nothing settles, its items stay, no read is due")
    func agentRestartIsLeftAlone() {
        let manager = makeManager()
        manager.knownItemIdentifiers = ["\(Self.agent):Item-0"]
        manager.itemCache[.visible] = [item(pid: 50, bundle: Self.agent)]
        let due = manager.runningApplicationsChanged(
            launched: [Process(pid: 51, bundleIdentifier: Self.agent)],
            quit: [Process(pid: 50, bundleIdentifier: Self.agent)],
            isAppProcess: { _ in true }
        )
        #expect(!manager.barSettling.isSettling)
        #expect(manager.itemCache[.visible].count == 1)
        #expect(due == (launched: false, quit: false))
    }

    @Test("Nothing changed, nothing due")
    func nothingDue() {
        #expect(makeManager().runningApplicationsChanged(launched: [], quit: []) == (launched: false, quit: false))
    }

    // MARK: Wiring

    @Test("Registration starts the watcher, its changes reach the cache, and cancelling stops it")
    func registrationWiresTheWatcher() {
        final class RunningList {
            var processes: Set<RunningApplicationsWatcher.Process> = []
        }
        let manager = makeManager()
        manager.itemCache[.visible] = [item(pid: 111, bundle: "com.example.menubar")]
        let list = RunningList()
        list.processes = [Process(pid: 111, bundleIdentifier: "com.example.menubar")]
        var registered = Set<AnyCancellable>()
        let watcher = manager.registerRunningApplicationEvents(into: &registered) { onChange in
            RunningApplicationsWatcher(read: { list.processes }, onChange: onChange)
        }
        #expect(watcher.isWatching)
        list.processes = []
        watcher.refresh()
        #expect(manager.itemCache[.visible].isEmpty, "the quit reached the purge")
        // Cancelled before the 1 s debounce, so no read of the real bar follows.
        registered.removeAll()
        #expect(!watcher.isWatching)
    }
}
