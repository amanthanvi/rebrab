//
//  RebrabBarListingLivenessTests.swift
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

/// #277: the Rebrab Bar, the Always Hidden panel and the Displays preview list only what publication published. The record
/// still decides each item's section and order; publication decides which items are listed. Before, every `layoutListing()`
/// added back the retained snapshot of an app that had quit, so the Bar listed it for as long as the app stayed quit.
///
/// Every app has its own PID here, and the concealed set is injected: the live mechanism is never read.
@MainActor
@Suite("The Rebrab Bar lists what publication published", .serialized)
struct RebrabBarListingLivenessTests {
    private let fixture = ListingFixture(prefix: "RebrabBarListingLiveness")
    /// Its own defaults store, so the app state's records never reach Rebrab's defaults or another test's (#217).
    private let suites = ScratchSuites(prefix: "RebrabBarListingLivenessState")
    private let appState: AppState

    init() {
        appState = AppState(defaultsStore: suites.store())
    }

    /// App name's item, drawn at x, with its own process.
    private static func tile(_ name: String, x: CGFloat, pid: pid_t) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.\(name)"), title: name.uppercased(), instanceIndex: 0),
            windowID: CGWindowID(x) + 1, ownerPID: pid, sourcePID: pid,
            bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: name.uppercased(), isOnScreen: true
        )
    }

    private static let x = tile("x", x: 100, pid: 410)
    private static let y = tile("y", x: 140, pid: 420)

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

    /// One publication of a walk listing walked, with these apps running, as `cacheItemsRegardless` makes it: rebucketed
    /// and kept to running owners by the pass's one read.
    private func publish(_ walked: [MenuBarItem], running: [RunningApplicationSnapshot.App], by controller: RebrabSectionController) {
        var walk = MenuBarItemCache(displayID: listingDisplay)
        walk[.visible] = walked
        appState.itemManager.itemCache = walk.rebucketedLive(
            backend: RebrabMenuBarBackend(), hider: controller, allowsAlwaysHidden: true, running: .make(running)
        )
    }

    /// What the Bar lists for section, through `ThawBarItems.items` with controller as the rules controller.
    private func bar(_ section: MenuBarSection.Name, _ controller: RebrabSectionController, alwaysHidden: Bool = true) -> [String] {
        RulesController.$override.withValue(.init(controller: controller)) {
            listingIDs(ThawBarItems.items(
                in: section, itemManager: appState.itemManager, switchedOff: [], replacedOriginals: [], allowsAlwaysHidden: alwaysHidden
            ))
        }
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

    @Test("A quit app's kept snapshot: the listing still has it, and the Bar doesn't, while a running app's item stays")
    func quitAppIsNotListed() throws {
        let controller = try controller(["hidden": [Self.x.uniqueIdentifier, Self.y.uniqueIdentifier]])
        retain([Self.x, Self.y], in: controller)
        publish([], running: [Self.app("y", 420)], by: controller)
        #expect(Set(listing(.hidden, controller)) == Set([Self.x, Self.y].map(\.uniqueIdentifier)), "layoutListing() adds the retained snapshot back")
        #expect(bar(.hidden, controller) == [Self.y.uniqueIdentifier])
    }

    // MARK: 2. #237's four cases

    @Test("#237's cases are listed: drawn among Visible, parked at x = -1, kept while its app runs, and in Hidden with Always Hidden off")
    func panelCasesAreListed() throws {
        let a = Self.tile("a", x: 60, pid: 430), b = Self.tile("b", x: 180, pid: 440), g = Self.tile("g", x: 120, pid: 450)
        let running = [Self.app("a", 430), Self.app("b", 440), Self.app("g", 450)]
        let controller = try controller(["alwaysHidden": [g.uniqueIdentifier]])

        publish([a, g, b], running: running, by: controller)
        #expect(bar(.alwaysHidden, controller) == [g.uniqueIdentifier], "drawn among the Visible ones")
        #expect(bar(.visible, controller) == [a, b].map(\.uniqueIdentifier))

        let parked = MenuBarItem(
            tag: g.tag, windowID: 900, ownerPID: 450, sourcePID: 450, bounds: CGRect(x: -1, y: 0, width: 24, height: 24), title: "G", isOnScreen: true
        )
        publish([a, parked], running: running, by: controller)
        #expect(bar(.alwaysHidden, controller) == [g.uniqueIdentifier], "parked")

        retain([g], in: controller)
        publish([a, b], running: running, by: controller)
        #expect(bar(.alwaysHidden, controller) == [g.uniqueIdentifier], "kept, and published while its app runs")

        var off = MenuBarItemCache(displayID: listingDisplay)
        off[.visible] = [a, g]
        appState.itemManager.itemCache = RebrabMenuBarBackend().rebucket(off, hider: controller, allowsAlwaysHidden: false)
        #expect(bar(.hidden, controller, alwaysHidden: false) == [g.uniqueIdentifier], "in Hidden with Always Hidden off")
        #expect(bar(.alwaysHidden, controller, alwaysHidden: false).isEmpty)
    }

    // MARK: 3 and 4. No-process copies

    @Test("#262's ownerless copy is listed while publication publishes it, and not once it drops it")
    func ownerlessCopyFollowsPublication() throws {
        let controller = try controller(["hidden": [Self.x.uniqueIdentifier]], concealed: ["com.x"])
        retain([Self.x], in: controller)
        publish([], running: [Self.app("x", 510)], by: controller)
        #expect(appState.itemManager.itemCache.managedItems.map(RebrabSectionController.isOwnerless) == [true], "the relaunch's copy")
        #expect(bar(.hidden, controller) == [Self.x.uniqueIdentifier])
        publish([], running: [], by: controller)
        #expect(bar(.hidden, controller).isEmpty, "its app quit")
    }

    @Test("#263's no-process copy is listed while publication publishes it, and not once it drops it")
    func noProcessCopyFollowsPublication() throws {
        let controller = try controller(["hidden": [Self.x.uniqueIdentifier]])
        retain([Self.x], in: controller)
        // Another app now has X's old PID, and X's app runs as 510.
        let other = RunningApplicationSnapshot.App(pid: 410, bundleIdentifier: "com.other", localizedName: "Other")
        publish([], running: [other, Self.app("x", 510)], by: controller)
        #expect(appState.itemManager.itemCache.managedItems.map(RebrabSectionController.isOwnerless) == [true], "cleared, kept by its app")
        #expect(bar(.hidden, controller) == [Self.x.uniqueIdentifier])
        publish([], running: [other], by: controller)
        #expect(bar(.hidden, controller).isEmpty, "its app quit")
    }

    // MARK: 5. Hosts

    @Test("A MenuBarAgent item is listed while published; after the host restarts the Bar lists it with no process, until no host runs (#283)")
    func hostsFollowPublication() throws {
        let hosted = MenuBarItem(
            tag: MenuBarItemTag(namespace: .menuBarAgent, title: "Hosted", instanceIndex: 0), windowID: 31,
            ownerPID: 100_600, sourcePID: 100_600, bounds: CGRect(x: 200, y: 0, width: 24, height: 24), title: "Hosted", isOnScreen: true
        )
        let controller = try controller(["hidden": [hosted.uniqueIdentifier]])
        let agent = { (pid: pid_t) in RunningApplicationSnapshot.App(pid: pid, bundleIdentifier: SharedConstants.menuBarHostingBundleID, localizedName: "MenuBarAgent") }
        publish([hosted], running: [agent(100_600)], by: controller)
        #expect(bar(.hidden, controller) == [hosted.uniqueIdentifier])

        retain([hosted], in: controller)
        publish([], running: [agent(100_601)], by: controller)
        #expect(bar(.hidden, controller) == [hosted.uniqueIdentifier], "its PID died with the host, and the host runs again")
        #expect(controller.retained[SectionLayoutRecord.key(hosted.uniqueIdentifier)]?.ownerPID == 100_600, "the store keeps the walked PID")

        publish([], running: [], by: controller)
        #expect(listing(.hidden, controller) == [hosted.uniqueIdentifier], "the listing adds it back")
        #expect(bar(.hidden, controller).isEmpty, "no host runs, so publication dropped it")
    }

    // MARK: 6. Launch

    @Test("Before the first pass, with retained snapshots loaded, the Bar lists none of them")
    func nothingRetainedBeforeTheFirstPass() throws {
        let controller = try controller(["hidden": [Self.x.uniqueIdentifier, Self.y.uniqueIdentifier]])
        retain([Self.x, Self.y], in: controller)
        appState.itemManager.itemCache = MenuBarItemCache(displayID: listingDisplay)
        #expect(listing(.hidden, controller).count == 2)
        #expect(bar(.hidden, controller).isEmpty)
    }

    // MARK: 7. An open Bar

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

    @Test("An open Bar updates: dropping an app from the published cache changes what it observes, and its next list drops it")
    func openBarUpdates() throws {
        let controller = try controller(["hidden": [Self.x.uniqueIdentifier, Self.y.uniqueIdentifier]])
        retain([Self.x, Self.y], in: controller)
        publish([], running: [Self.app("x", 410), Self.app("y", 420)], by: controller)
        let fired = Fired()
        let before = withObservationTracking {
            bar(.hidden, controller)
        } onChange: {
            fired.set()
        }
        #expect(Set(before) == Set([Self.x, Self.y].map(\.uniqueIdentifier)))
        publish([], running: [Self.app("y", 420)], by: controller)
        #expect(fired.value, "the Bar's inputs changed")
        #expect(bar(.hidden, controller) == [Self.y.uniqueIdentifier])
    }

    // MARK: 8. The sort and a profile capture

    @Test("A profile capture and the A–Z sort still have the quit app's snapshot, so it keeps its slot")
    func sortAndCaptureKeepTheQuitApp() throws {
        let controller = try controller(["hidden": [Self.x.uniqueIdentifier, Self.y.uniqueIdentifier]])
        retain([Self.x, Self.y], in: controller)
        publish([], running: [Self.app("y", 420)], by: controller)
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
        #expect(bar(.alwaysHidden, controller) == [Self.x.uniqueIdentifier])
    }

    // MARK: 10. The Displays preview

    @Test("The Displays preview lists what the Bar does: a quit app's kept snapshot isn't listed")
    func previewFollowsTheBar() throws {
        let controller = try controller(["hidden": [Self.x.uniqueIdentifier, Self.y.uniqueIdentifier]])
        retain([Self.x, Self.y], in: controller)
        publish([], running: [Self.app("y", 420)], by: controller)
        let preview = RulesController.$override.withValue(.init(controller: controller)) {
            ThawBarPreview.items(in: .hidden, itemManager: appState.itemManager, appState: appState)
        }
        #expect(listingIDs(preview) == [Self.y.uniqueIdentifier])
    }
}
