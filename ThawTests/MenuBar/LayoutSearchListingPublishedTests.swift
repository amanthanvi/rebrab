//
//  LayoutSearchListingPublishedTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Observation
import Testing
@testable import Thaw

/// #282: Layout and Search list by publication's rule, as the Rebrab Bar does since #277. The record decides each item's
/// section and order, and publication decides which items are listed (`MenuBarItemManager.publishedListing`). The main actor
/// reads no running list: before, `DisplayedItemInventory` judged a retained snapshot by the pass's read and its liveness by a
/// read of its own, at another instant.
///
/// Every app has its own PID, and none is a running process (they're ≥ 100000), so nothing here can be saved by a read of the
/// machine. The concealed set is injected: the live mechanism is never read.
@MainActor
@Suite("Layout and Search list what publication published", .serialized, .scratchDefaults)
struct LayoutSearchListingPublishedTests {
    private let fixture = ListingFixture(prefix: "LayoutSearchListingPublished")
    /// Its own defaults store, so the app state's records never reach Rebrab's defaults or another test's (#217).
    private let suites = ScratchSuites(prefix: "LayoutSearchListingPublishedState")
    private let appState: AppState

    init() {
        appState = AppState(defaultsStore: suites.store())
        appState.settings.layout.enableAlwaysHiddenSection = true
    }

    /// App name's item, drawn at x, with its own process.
    private static func tile(_ name: String, x: CGFloat, pid: pid_t, instance: Int = 0) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.\(name)"), title: name.uppercased(), instanceIndex: instance),
            windowID: CGWindowID(x) + CGWindowID(instance) + 1, ownerPID: pid, sourcePID: pid,
            bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: name.uppercased(), isOnScreen: true
        )
    }

    private static let x = tile("x", x: 100, pid: 100_410)
    private static let y = tile("y", x: 140, pid: 100_420)

    /// App name, running as pid.
    private static func app(_ name: String, _ pid: pid_t) -> RunningApplicationSnapshot.App {
        .init(pid: pid, bundleIdentifier: "com.\(name)", localizedName: name.uppercased())
    }

    /// A controller with this record, concealing nothing unless told, and no pass read yet.
    private func controller(_ saved: [String: [String]], concealed: Set<String> = []) throws -> RebrabSectionController {
        let controller = try fixture.controller(saved: saved)
        controller.ownerlessInputs.concealed = { concealed }
        controller.ownerlessInputs.running = nil
        return controller
    }

    /// One publication of a walk listing walked, with these apps running, as `cacheItemsRegardless` makes it.
    private func publish(_ walked: [MenuBarItem], running: [RunningApplicationSnapshot.App], by controller: RebrabSectionController) {
        var walk = MenuBarItemCache(displayID: listingDisplay)
        walk[.visible] = walked
        appState.itemManager.itemCache = walk.rebucketedLive(
            backend: RebrabMenuBarBackend(), hider: controller, allowsAlwaysHidden: true, running: .make(running)
        )
    }

    /// What Layout and Search read: `DisplayedItemInventory`, with controller as the app's section controller and as the rules
    /// controller (`layoutProjected` reads it).
    private func inventory(_ controller: RebrabSectionController) -> MenuBarItemCache {
        appState.menuBarManager.sectionController = controller
        return RulesController.$override.withValue(.init(controller: controller)) {
            DisplayedItemInventory.cache(appState: appState)
        }
    }

    private func listed(_ section: MenuBarSection.Name, _ controller: RebrabSectionController) -> [String] {
        listingIDs(inventory(controller)[section])
    }

    private func listing(_ section: MenuBarSection.Name, _ controller: RebrabSectionController) -> [String] {
        listingIDs(appState.itemManager.layoutListing(hider: controller, allowsAlwaysHidden: true)[section])
    }

    /// Retains each item, as the controller does while the bar draws it.
    private func retain(_ items: [MenuBarItem], in controller: RebrabSectionController) {
        for item in items {
            controller.retained[SectionLayoutRecord.key(item.uniqueIdentifier)] = item
        }
    }

    // MARK: 1. A quit app

    @Test("A quit app's kept snapshot: the listing still has it, and Layout and Search don't, while a running app's item stays")
    func quitAppIsNotListed() throws {
        let controller = try controller(["hidden": [Self.x.uniqueIdentifier, Self.y.uniqueIdentifier]])
        retain([Self.x, Self.y], in: controller)
        publish([], running: [Self.app("y", 100_420)], by: controller)
        #expect(Set(listing(.hidden, controller)) == Set([Self.x, Self.y].map(\.uniqueIdentifier)), "layoutListing() adds the retained snapshot back")
        #expect(listed(.hidden, controller) == [Self.y.uniqueIdentifier])
    }

    // MARK: 2. #237's cases, through Layout's inventory

    @Test("#237's cases are listed: drawn among Visible, parked at x = -1, kept while its app runs, in Hidden with Always Hidden off; a quit app's Always Hidden member isn't")
    func panelCasesAreListed() throws {
        let a = Self.tile("a", x: 60, pid: 100_430), b = Self.tile("b", x: 180, pid: 100_440), g = Self.tile("g", x: 120, pid: 100_450)
        let q = Self.tile("q", x: 220, pid: 100_460)
        let running = [Self.app("a", 100_430), Self.app("b", 100_440), Self.app("g", 100_450)]
        let controller = try controller(["alwaysHidden": [g.uniqueIdentifier, q.uniqueIdentifier]])

        publish([a, g, b], running: running, by: controller)
        #expect(listed(.alwaysHidden, controller) == [g.uniqueIdentifier], "drawn among the Visible ones")
        #expect(listed(.visible, controller) == [a, b].map(\.uniqueIdentifier))

        let parked = MenuBarItem(
            tag: g.tag, windowID: 900, ownerPID: 100_450, sourcePID: 100_450, bounds: CGRect(x: -1, y: 0, width: 24, height: 24), title: "G", isOnScreen: true
        )
        publish([a, parked], running: running, by: controller)
        #expect(listed(.alwaysHidden, controller) == [g.uniqueIdentifier], "parked")

        retain([g, q], in: controller)
        publish([a, b], running: running, by: controller)
        #expect(listed(.alwaysHidden, controller) == [g.uniqueIdentifier], "g kept and published while its app runs; q's app quit")

        appState.settings.layout.enableAlwaysHiddenSection = false
        var off = MenuBarItemCache(displayID: listingDisplay)
        off[.visible] = [a, g]
        appState.itemManager.itemCache = off.rebucketedLive(
            backend: RebrabMenuBarBackend(), hider: controller, allowsAlwaysHidden: false, running: .make(running)
        )
        #expect(listed(.hidden, controller) == [g.uniqueIdentifier], "in Hidden with Always Hidden off")
        #expect(listed(.alwaysHidden, controller).isEmpty)
    }

    // MARK: 3. No-process copies

    @Test("#262's ownerless copy is listed while publication publishes it, and not once it drops it")
    func ownerlessCopyFollowsPublication() throws {
        let controller = try controller(["hidden": [Self.x.uniqueIdentifier]], concealed: ["com.x"])
        retain([Self.x], in: controller)
        publish([], running: [Self.app("x", 100_510)], by: controller)
        #expect(appState.itemManager.itemCache.managedItems.map(RebrabSectionController.isOwnerless) == [true], "the relaunch's copy")
        #expect(listed(.hidden, controller) == [Self.x.uniqueIdentifier])
        publish([], running: [], by: controller)
        #expect(listed(.hidden, controller).isEmpty, "its app quit")
    }

    @Test("#263's no-process copy is listed while publication publishes it, and not once it drops it")
    func noProcessCopyFollowsPublication() throws {
        let controller = try controller(["hidden": [Self.x.uniqueIdentifier]])
        retain([Self.x], in: controller)
        // Another app now has X's old PID, and X's app runs as 100510.
        let other = RunningApplicationSnapshot.App(pid: 100_410, bundleIdentifier: "com.other", localizedName: "Other")
        publish([], running: [other, Self.app("x", 100_510)], by: controller)
        #expect(appState.itemManager.itemCache.managedItems.map(RebrabSectionController.isOwnerless) == [true], "cleared, kept by its app")
        #expect(listed(.hidden, controller) == [Self.x.uniqueIdentifier])
        publish([], running: [other], by: controller)
        #expect(listed(.hidden, controller).isEmpty, "its app quit")
    }

    // MARK: 4. Hosts

    /// MenuBarAgent, running as pid.
    private static func agent(_ pid: pid_t) -> RunningApplicationSnapshot.App {
        .init(pid: pid, bundleIdentifier: SharedConstants.menuBarHostingBundleID, localizedName: "MenuBarAgent")
    }

    @Test("A MenuBarAgent item is listed while published; after the host restarts it stays listed with no process, until no host runs (#283)")
    func hostsFollowPublication() throws {
        let hosted = MenuBarItem(
            tag: MenuBarItemTag(namespace: .menuBarAgent, title: "Hosted", instanceIndex: 0), windowID: 31,
            ownerPID: 100_600, sourcePID: 100_600, bounds: CGRect(x: 200, y: 0, width: 24, height: 24), title: "Hosted", isOnScreen: true
        )
        let controller = try controller(["hidden": [hosted.uniqueIdentifier]])
        publish([hosted], running: [Self.agent(100_600)], by: controller)
        #expect(listed(.hidden, controller) == [hosted.uniqueIdentifier])

        retain([hosted], in: controller)
        publish([], running: [Self.agent(100_601)], by: controller)
        #expect(listed(.hidden, controller) == [hosted.uniqueIdentifier], "its PID died with the host, and the host runs again")
        #expect(appState.itemManager.itemCache[.hidden].map(RebrabSectionController.isOwnerless) == [true], "with no process")
        #expect(controller.retained[SectionLayoutRecord.key(hosted.uniqueIdentifier)]?.ownerPID == 100_600, "the store keeps the walked PID")

        publish([], running: [], by: controller)
        #expect(listing(.hidden, controller) == [hosted.uniqueIdentifier], "the listing adds it back")
        #expect(listed(.hidden, controller).isEmpty, "no host runs, so publication dropped it")
    }

    // MARK: 5. Launch

    @Test("Before the first pass, with retained snapshots loaded, Layout and Search list none of them, even one whose PID runs")
    func nothingRetainedBeforeTheFirstPass() throws {
        // A snapshot carrying this test's own PID: the old rule's read of the running apps would have kept it.
        let alive = Self.tile("alive", x: 100, pid: ProcessInfo.processInfo.processIdentifier)
        let controller = try controller(["hidden": [alive.uniqueIdentifier, Self.y.uniqueIdentifier]])
        retain([alive, Self.y], in: controller)
        appState.itemManager.itemCache = MenuBarItemCache(displayID: listingDisplay)
        #expect(listing(.hidden, controller).count == 2)
        #expect(listed(.hidden, controller).isEmpty)
    }

    // MARK: 6. No read on the main actor

    @Test("A published item whose PID runs nowhere is listed: Layout and Search read no running list")
    func publishedItemNeedsNoRunningProcess() throws {
        let controller = try controller([:])
        var cache = MenuBarItemCache(displayID: listingDisplay)
        cache[.visible] = [Self.tile("ghost", x: 100, pid: 100_999)]
        appState.itemManager.itemCache = cache
        #expect(listed(.visible, controller) == [cache[.visible][0].uniqueIdentifier])
    }

    // MARK: 7. An open list

    /// Whether an observed change fired.
    private final class Fired: @unchecked Sendable {
        private let lock = NSLock()
        private var fired = false
        var value: Bool {
            lock.withLock { fired }
        }

        func set() {
            lock.withLock { fired = true }
        }
    }

    @Test("An open list updates: dropping an app from the published cache changes what it observes, and its next list drops it")
    func openListUpdates() throws {
        let controller = try controller(["hidden": [Self.x.uniqueIdentifier, Self.y.uniqueIdentifier]])
        retain([Self.x, Self.y], in: controller)
        publish([], running: [Self.app("x", 100_410), Self.app("y", 100_420)], by: controller)
        let fired = Fired()
        let before = withObservationTracking {
            listed(.hidden, controller)
        } onChange: {
            fired.set()
        }
        #expect(Set(before) == Set([Self.x, Self.y].map(\.uniqueIdentifier)))
        publish([], running: [Self.app("y", 100_420)], by: controller)
        #expect(fired.value, "the inventory's inputs changed")
        #expect(listed(.hidden, controller) == [Self.y.uniqueIdentifier])
    }

    // MARK: 8. The sort and a profile capture

    @Test("A profile capture and the A–Z sort still have the quit app's snapshot, so it keeps its slot")
    func sortAndCaptureKeepTheQuitApp() throws {
        let controller = try controller(["hidden": [Self.x.uniqueIdentifier, Self.y.uniqueIdentifier]])
        retain([Self.x, Self.y], in: controller)
        publish([], running: [Self.app("y", 100_420)], by: controller)
        let order = RulesController.$override.withValue(.init(controller: controller)) {
            appState.itemManager.computeSectionOrder(from: appState.itemManager.layoutListing(hider: controller, allowsAlwaysHidden: true))
        }
        #expect(order.values.contains { $0.contains(Self.x.uniqueIdentifier) }, "a profile capture records it")
        let sorted = appState.itemManager.sortListing(in: .hidden, controller: controller, allowsAlwaysHidden: true)
        #expect(listingIDs(sorted).contains(Self.x.uniqueIdentifier), "the sort keeps its slot")
    }

    // MARK: 9. A record changed since publication

    @Test("An item just moved to Always Hidden, published under its old section, is listed in Always Hidden")
    func recordChangedSincePublication() throws {
        let controller = try controller(["alwaysHidden": [Self.x.uniqueIdentifier]])
        var cache = MenuBarItemCache(displayID: listingDisplay)
        cache[.hidden] = [Self.x]
        appState.itemManager.itemCache = cache
        #expect(listed(.alwaysHidden, controller) == [Self.x.uniqueIdentifier])
    }

    @Test("A retained key assigned to a section between passes shows one pass later: absent before publication, present after")
    func recordChangeWindow() throws {
        let controller = try controller([:])
        retain([Self.x], in: controller)
        publish([], running: [Self.app("x", 100_410)], by: controller)
        controller.setSection(.hidden, identifier: Self.x.uniqueIdentifier)
        #expect(listing(.hidden, controller) == [Self.x.uniqueIdentifier], "the listing adds the retained snapshot")
        #expect(listed(.hidden, controller).isEmpty, "publication hasn't published it yet")
        publish([], running: [Self.app("x", 100_410)], by: controller)
        #expect(listed(.hidden, controller) == [Self.x.uniqueIdentifier], "the next pass does")
    }

    // MARK: 10. The readers

    @Test("A quit app's item is in no list: the editor's items, Search's candidates, and `rebrab://move-item`'s snapshot")
    func everyReaderDropsTheQuitApp() throws {
        let controller = try controller(["hidden": [Self.x.uniqueIdentifier, Self.y.uniqueIdentifier]])
        retain([Self.x, Self.y], in: controller)
        publish([], running: [Self.app("y", 100_420)], by: controller)
        let published = inventory(controller)
        RulesController.$override.withValue(.init(controller: controller)) {
            #expect(listingIDs(LayoutDisplayedItems.editorItems(in: .hidden, appState: appState)) == [Self.y.uniqueIdentifier])
            #expect(listingIDs(LayoutDisplayedItems.items(in: .hidden, appState: appState)) == [Self.y.uniqueIdentifier])
            let snapshot = LayoutBatchMoveExecutor.snapshot(appState: appState)
            #expect(snapshot.sections[.hidden]?.map(\.id) == [Self.y.uniqueIdentifier], "the headless move-item path")
        }
        #expect(MenuBarSearchInventory(published).candidates.map(\.identityKey) == [Self.y.uniqueIdentifier], "Search")
    }

    @Test("A press on a no-process copy whose app has quit is refused")
    func pressOnANoProcessCopyIsRefused() {
        let copy = RebrabSectionController.withoutProcess(Self.x)
        ConcealedPress.$runningPIDs.withValue({ _ in [] }) {
            #expect(appState.itemManager.resolvedForClick(copy) == nil)
        }
        ConcealedPress.$runningPIDs.withValue({ _ in [100_510] }) {
            #expect(appState.itemManager.resolvedForClick(copy)?.sourcePID == 100_510, "one running process is pressed")
        }
    }

    // MARK: 11. Two copies of one app

    @Test("Two copies of one app are both listed while published, and the survivor stays when one quits")
    func twoCopies() throws {
        let a = Self.tile("x", x: 100, pid: 100_511), b = Self.tile("x", x: 130, pid: 100_512, instance: 1)
        let controller = try controller([:])
        publish([a, b], running: [Self.app("x", 100_511), Self.app("x", 100_512)], by: controller)
        #expect(Set(listed(.visible, controller)) == Set([a, b].map(\.uniqueIdentifier)))
        appState.itemManager.purgeItems(ownedBy: 100_512, bundleIdentifier: "com.x")
        #expect(listed(.visible, controller) == [a.uniqueIdentifier])
    }

    @Test("Two copies running and a snapshot whose PID another app took: its no-process copy is listed, as publication keeps it")
    func staleSnapshotOfTwoCopies() throws {
        let controller = try controller(["hidden": [Self.x.uniqueIdentifier]])
        retain([Self.x], in: controller)
        let other = RunningApplicationSnapshot.App(pid: 100_410, bundleIdentifier: "com.other", localizedName: "Other")
        publish([], running: [other, Self.app("x", 100_511), Self.app("x", 100_512)], by: controller)
        #expect(appState.itemManager.itemCache.managedItems.map(RebrabSectionController.isOwnerless) == [true])
        #expect(listed(.hidden, controller) == [Self.x.uniqueIdentifier])
        publish([], running: [other], by: controller)
        #expect(listed(.hidden, controller).isEmpty, "both copies quit")
    }
}
