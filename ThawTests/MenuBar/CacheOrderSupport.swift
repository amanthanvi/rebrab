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
final class ListingHider: SectionHiding {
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
    func isMenuOpen(forItem _: String) async -> Bool { false }
    func hidingDidChange() { /* Not used. */ }
    func revealWillStart(alreadyRevealed _: Bool) { /* Not used. */ }
    func restoreOrder(revealing _: MenuBarSectionName) async { /* Not used. */ }
    func orderDidCommit() { /* Not used. */ }
}

/// A clock the tests move.
@MainActor
final class ListingClock {
    var now = ContinuousClock.now
    func advance(_ seconds: Int) { now = now + .seconds(seconds) }
}

typealias ListingPlaces = [String: MechanismPositionStore.BarPlace]

/// The one display of the tests, and its bar.
let listingDisplay: CGDirectDisplayID = 1
let listingBar = CGRect(x: 0, y: 0, width: 2000, height: 33)

func listingTile(_ name: String, x: CGFloat) -> MenuBarItem {
    MenuBarItem(
        tag: MenuBarItemTag(namespace: .string("com.\(name)"), title: name.uppercased(), instanceIndex: 0),
        windowID: CGWindowID(x) + 1, ownerPID: 100, sourcePID: 200,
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
    let clock = ListingClock()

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
