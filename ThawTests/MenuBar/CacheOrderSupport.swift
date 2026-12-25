//
//  CacheOrderSupport.swift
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

/// What the Layout listing tests (CacheOrderTests, CacheOrderCallerTests) share.
@MainActor
class ListingHider: SectionHiding {
    var unavailableReason: String?
    var isPerApp = false
    var perAppHidden: Set<String> = []
    var perAppUntracked: Set<String> = []
    var perAppChangedExternally: Set<String> = []
    func apply(_ plan: HidingPlan, presenting _: Set<String>) async -> HidingApplyOutcome { .applied(plan) }
    func userWantsHidden(_: Set<String>) { /* Not used. */ }
}

@MainActor
final class ListingContext: SectionControlContext {
    var liveItems: [MenuBarItem] = []
    var savedSectionOrder: [String: [String]] = [:]
    var tempShowInterval: TimeInterval = 1
    var isOrderApplyPending = false
}

/// A test's context answers only what its test asks.
extension SectionControlContext {
    func isMenuOpen(forItem _: String) async -> Bool { false }
    func hidingDidChange() { /* Not used. */ }
    func revealWillStart(alreadyRevealed _: Bool) { /* Not used. */ }
    func restoreOrder(revealing _: MenuBarSectionName) async { /* Not used. */ }
    func orderDidCommit() { /* Not used. */ }
}

typealias ListingPlaces = [String: MechanismPositionStore.BarPlace]

/// The one display of the tests, and its bar.
let listingDisplay: CGDirectDisplayID = 1
let listingBar = CGRect(x: 0, y: 0, width: 2000, height: 33)

/// App name's item, drawn at x: Control Center's (100) for the app (200), or its own process's.
func listingTile(_ name: String, x: CGFloat, pid: pid_t? = nil, instance: Int = 0) -> MenuBarItem {
    MenuBarItem(
        tag: MenuBarItemTag(namespace: .string("com.\(name)"), title: name.uppercased(), instanceIndex: instance),
        windowID: CGWindowID(x) + CGWindowID(instance) + 1, ownerPID: pid ?? 100, sourcePID: pid ?? 200,
        bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: name.uppercased(), isOnScreen: true
    )
}

/// A tile whose frame is parked (x = −1, on screen), as an undrawn or switched-off item's is.
func parkedTile(_ name: String) -> MenuBarItem {
    MenuBarItem(
        tag: MenuBarItemTag(namespace: .string("com.\(name)"), title: name.uppercased(), instanceIndex: 0),
        windowID: 900, ownerPID: 100, sourcePID: 200,
        bounds: CGRect(x: -1, y: 0, width: 24, height: 24), title: name.uppercased(), isOnScreen: true
    )
}

func listingIDs(_ items: [MenuBarItem]) -> [String] { items.map(\.uniqueIdentifier) }

/// A suite's controllers, clock and bar reads.
@MainActor
final class ListingFixture {
    private let suites: ScratchSuites
    let clock = TestClock()

    init(prefix: String) { suites = ScratchSuites(prefix: prefix) }

    /// Scratch defaults for something else that persists.
    func defaults() throws -> UserDefaults { try #require(suites.make()) }

    func controller(saved: [String: [String]], context: ListingContext = ListingContext()) throws -> RebrabSectionController {
        let defaults = try #require(suites.make())
        context.savedSectionOrder = saved
        let controller = RebrabSectionController(context: context, hider: ListingHider(), defaults: defaults, ownBundleIDs: [])
        controller.listing.now = { [clock] in clock.now }
        controller.listing.displayBounds = { _ in CGRect(x: 0, y: 0, width: 2000, height: 600) }
        return controller
    }

    /// A cache of Visible tiles named left to right, on the test display.
    func cache(_ names: [String]) -> MenuBarItemCache {
        var cache = MenuBarItemCache(displayID: listingDisplay)
        cache[.visible] = names.enumerated().map { listingTile($1, x: CGFloat($0) * 30 + 100) }
        return cache
    }

    /// The controller reads the bar, which draws `drawn` (`.bar`) and puts `elsewhere` somewhere else, for this cache.
    func observe(_ controller: RebrabSectionController, _ cache: MenuBarItemCache, drawn: [String], elsewhere: [String] = []) {
        let places = Dictionary(uniqueKeysWithValues: drawn.map { ($0, MechanismPositionStore.BarPlace.bar) } + elsewhere.map { ($0, .hidden) })
        controller.listing.read = { _ in BarRead(places: places, barFrame: listingBar) }
        controller.cacheDidPublish(cache)
    }

    /// What Layout lists: the published cache (rebucket), then the Layout projection.
    func listed(_ controller: RebrabSectionController, _ cache: MenuBarItemCache, folded: @escaping (MenuBarItem) -> Bool = { _ in false }) -> [String] {
        let published = RebrabMenuBarBackend().rebucket(cache, hider: controller, allowsAlwaysHidden: false)
        return listingIDs(controller.layoutOrdered(published[.visible], in: .visible, on: cache.displayID, isOverflowed: folded))
    }
}

/// A suite that lists what it publishes into an app state of its own.
@MainActor
protocol ListingSuite {
    var fixture: ListingFixture { get }
    var appState: AppState { get }
}

/// A suite that publishes walks, as `cacheItemsRegardless` makes them.
@MainActor
protocol WalkListingSuite: ListingSuite {}

extension WalkListingSuite {
    /// App name, running as pid.
    static func app(_ name: String, _ pid: pid_t) -> RunningApplicationSnapshot.App {
        .init(pid: pid, bundleIdentifier: "com.\(name)", localizedName: name.uppercased())
    }

    /// A controller with this record, concealing nothing unless told, and no pass read yet.
    func controller(_ saved: [String: [String]], concealed: Set<String> = []) throws -> RebrabSectionController {
        let controller = try fixture.controller(saved: saved)
        controller.ownerlessInputs.concealed = { concealed }
        controller.ownerlessInputs.running = nil
        return controller
    }

    /// One publication of a walk listing walked, with these apps running: rebucketed and kept to running owners by the
    /// pass's one read.
    func publish(_ walked: [MenuBarItem], running: [RunningApplicationSnapshot.App], by controller: RebrabSectionController) {
        var walk = MenuBarItemCache(displayID: listingDisplay)
        walk[.visible] = walked
        appState.itemManager.itemCache = walk.rebucketedLive(
            backend: RebrabMenuBarBackend(), hider: controller, allowsAlwaysHidden: true, running: .make(running)
        )
    }

    func listing(_ section: MenuBarSection.Name, _ controller: RebrabSectionController) -> [String] {
        listingIDs(appState.itemManager.layoutListing(hider: controller, allowsAlwaysHidden: true)[section])
    }

    /// Retains each item, as the controller does while the bar draws it.
    func retain(_ items: [MenuBarItem], in controller: RebrabSectionController) {
        for item in items {
            controller.retained[SectionLayoutRecord.key(item.uniqueIdentifier)] = item
        }
    }
}

/// A suite that publishes sections as given and reads them in Layout's order.
@MainActor
protocol SectionListingSuite: ListingSuite {}

extension SectionListingSuite {
    /// A controller with this record, made the app's section controller and the rules controller the listing reads.
    func controller(_ saved: [String: [String]]) throws -> RebrabSectionController {
        let controller = try fixture.controller(saved: saved)
        controller.ownerlessInputs.running = nil
        appState.menuBarManager.sectionController = controller
        return controller
    }

    func publish(_ sections: [MenuBarSectionName: [MenuBarItem]]) {
        var cache = MenuBarItemCache(displayID: listingDisplay)
        for (section, items) in sections {
            cache[section] = items
        }
        appState.itemManager.itemCache = cache
    }

    /// A gate of its own with Hidden locked, reading the app's section controller's record.
    func lockHidden() throws {
        let gate = try RevealGate(defaults: fixture.defaults(), observesSystem: false)
        gate.attach(appState.menuBarManager)
        gate.settings.setLocks(true, .hidden)
        appState.menuBarManager.revealGate = gate
    }
}
