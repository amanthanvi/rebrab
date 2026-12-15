//
//  NoProcessCopyPurgeTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw
import ThawModuleKit

/// #282: the no-process copies of an app that quit leave the published cache in the change that shows it quit, by that change
/// and the controller's latest pass read, with no read of its own. Every PID here is one no machine process has (≥ 100000).
@MainActor
@Suite("An app's quit takes its no-process copies out of the cache", .serialized)
struct NoProcessCopyPurgeTests {
    private let fixture = ListingFixture(prefix: "NoProcessCopyPurge")
    private let suites = ScratchSuites(prefix: "NoProcessCopyPurgeState")
    private typealias Process = RunningApplicationsWatcher.Process

    private func app(_ bundle: String, _ pid: pid_t) -> RunningApplicationSnapshot.App {
        .init(pid: pid, bundleIdentifier: bundle, localizedName: bundle)
    }

    /// A manager whose cache holds `items` in Hidden, with a controller whose latest pass read is `read`.
    private func makeWorld(
        holding items: [MenuBarItem],
        read: [RunningApplicationSnapshot.App]?
    ) throws -> (manager: MenuBarItemManager, controller: RebrabSectionController) {
        let manager = MenuBarItemManager(defaultsStore: suites.store())
        manager.barSettling.attach(.idle)
        manager.concealedLaunchBundleIDs = { [] }
        manager.itemCache[.hidden] = items
        let controller = try fixture.controller(saved: [:])
        controller.ownerlessInputs.running = read.map { .make($0) }
        return (manager, controller)
    }

    private func copy(_ bundle: String) -> MenuBarItem {
        RebrabSectionController.withoutProcess(MenuBarItem(
            tag: MenuBarItemTag(namespace: .string(bundle), title: "Item", instanceIndex: 0),
            windowID: 77, ownerPID: 100_410, sourcePID: 100_410,
            bounds: CGRect(x: 100, y: 0, width: 24, height: 24), title: "Item", isOnScreen: true
        ))
    }

    private func change(
        _ world: (manager: MenuBarItemManager, controller: RebrabSectionController),
        launched: [Process] = [],
        quit: [Process]
    ) -> (launched: Bool, quit: Bool) {
        RulesController.$override.withValue(.init(controller: world.controller)) {
            world.manager.runningApplicationsChanged(launched: launched, quit: quit, isAppProcess: { _ in false })
        }
    }

    // MARK: The change

    @Test("A no-process copy is removed in the same change as its app's quit, and the quit read is due")
    func removedInTheQuitsChange() throws {
        let world = try makeWorld(holding: [copy("com.x")], read: [app("com.x", 100_410)])
        let due = change(world, quit: [Process(pid: 100_410, bundleIdentifier: "com.x")])
        #expect(world.manager.itemCache[.hidden].isEmpty)
        #expect(due.quit, "the removal counts toward the 1 s read")
    }

    @Test("A quit and a launch of the same app in one change keep the copy")
    func relaunchKeepsIt() throws {
        let world = try makeWorld(holding: [copy("com.x")], read: [app("com.x", 100_410)])
        _ = change(world, launched: [Process(pid: 100_777, bundleIdentifier: "com.x")], quit: [Process(pid: 100_410, bundleIdentifier: "com.x")])
        #expect(world.manager.itemCache[.hidden].count == 1)
    }

    @Test("Another process of the app in the latest read keeps the copy")
    func anotherCopyKeepsIt() throws {
        let world = try makeWorld(holding: [copy("com.x")], read: [app("com.x", 100_410), app("com.x", 100_411)])
        _ = change(world, quit: [Process(pid: 100_410, bundleIdentifier: "com.x")])
        #expect(world.manager.itemCache[.hidden].count == 1)
    }

    @Test("Without a pass read the copy stays for the tick")
    func nilReadKeepsIt() throws {
        let world = try makeWorld(holding: [copy("com.x")], read: nil)
        _ = change(world, quit: [Process(pid: 100_410, bundleIdentifier: "com.x")])
        #expect(world.manager.itemCache[.hidden].count == 1)
    }

    @Test("A host's namespace is never matched, nor an app's walked item that names its process")
    func hostsAndWalkedItemsStay() throws {
        let host = copy("com.apple.controlcenter")
        let walked = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.y"), title: "Y", instanceIndex: 0),
            windowID: 78, ownerPID: 100_420, sourcePID: 100_420,
            bounds: CGRect(x: 140, y: 0, width: 24, height: 24), title: "Y", isOnScreen: true
        )
        let world = try makeWorld(holding: [host, walked], read: [app("com.apple.controlcenter", 100_410), app("com.y", 100_420)])
        _ = change(world, quit: [Process(pid: 100_410, bundleIdentifier: "com.apple.controlcenter")])
        #expect(world.manager.itemCache[.hidden] == [host, walked])
    }

    @Test("Another app's quit leaves the copy and the cache alone")
    func anotherAppsQuitLeavesIt() throws {
        let world = try makeWorld(holding: [copy("com.x")], read: [app("com.z", 100_999)])
        let before = world.manager.itemCache
        _ = change(world, quit: [Process(pid: 100_999, bundleIdentifier: "com.z")])
        #expect(world.manager.itemCache == before)
    }

    // MARK: The decision

    @Test("A bundle leaves only when it quit, none of it started, and no other process of it is in the latest read")
    func decision() {
        let read = RunningApplicationSnapshot.make([app("com.x", 1), app("com.x", 2), app("com.y", 3)])
        let quitX = [(pid: pid_t(1), bundleIdentifier: String?("com.x"))]
        #expect(NoProcessCopyPurge.departedBundles(quit: quitX, launchedBundles: [], latest: read).isEmpty, "process 2 of X still runs")
        let both = [(pid: pid_t(1), bundleIdentifier: String?("com.x")), (pid: 2, bundleIdentifier: "com.x")]
        #expect(NoProcessCopyPurge.departedBundles(quit: both, launchedBundles: [], latest: read) == ["com.x"])
        #expect(NoProcessCopyPurge.departedBundles(quit: both, launchedBundles: ["com.x"], latest: read).isEmpty)
        #expect(NoProcessCopyPurge.departedBundles(quit: both, launchedBundles: [], latest: nil).isEmpty)
        #expect(NoProcessCopyPurge.departedBundles(quit: [(pid: 9, bundleIdentifier: nil)], launchedBundles: [], latest: read).isEmpty)
    }
}
