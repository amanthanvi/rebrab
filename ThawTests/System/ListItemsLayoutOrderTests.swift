//
//  ListItemsLayoutOrderTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// #390: `rebrab://list-items` and Layout's "Same app" list in Layout's order and sections (`DisplayedItemInventory`), not in
/// `managedItems`' order.
///
/// Every app has its own PID, and none is a running process (they're ≥ 100000).
@MainActor
@Suite("list-items and Same app list in Layout's order", .serialized, .scratchDefaults)
struct ListItemsLayoutOrderTests: SectionListingSuite {
    let fixture = ListingFixture(prefix: "ListItemsLayoutOrder")
    private let suites = ScratchSuites(prefix: "ListItemsLayoutOrderState")
    let appState: AppState

    init() {
        appState = AppState(defaultsStore: suites.store())
        appState.settings.layout.enableAlwaysHiddenSection = true
    }

    private static let a = listingTile("a", x: 100, pid: 100_610)
    private static let b = listingTile("b", x: 140, pid: 100_620)
    private static let c = listingTile("c", x: 180, pid: 100_630)
    private static let h = listingTile("h", x: 220, pid: 100_640)
    /// Retained only: its key is assigned to Hidden, and the published cache doesn't hold it.
    private static let x = listingTile("x", x: 260, pid: 100_650)

    /// list-items' items, read through the live environment.
    private func listItems(_ controller: RebrabSectionController) -> [LauncherURIPayload.Item] {
        RulesController.$override.withValue(.init(controller: controller)) {
            SettingsURIHandler.LauncherEnvironment(appState: appState).items()
        }
    }

    private func sameApp(_ item: MenuBarItem, _ controller: RebrabSectionController) -> [LayoutAppSiblings.Sibling] {
        RulesController.$override.withValue(.init(controller: controller)) {
            LayoutAppSiblings.listed(for: item, in: appState)
        }
    }

    // MARK: Order

    @Test("T1: list-items lists Visible in the bar's order, not managedItems', and the same items")
    func visibleInBarOrder() throws {
        let controller = try controller([:])
        // Stored as a walk leaves an unassigned Visible item: not left to right.
        publish([.visible: [Self.c, Self.a, Self.b]])
        let items = listItems(controller)

        #expect(appState.itemManager.managedItems.map(\.uniqueIdentifier) == [Self.c, Self.a, Self.b].map(\.uniqueIdentifier))
        #expect(items.map(\.id) == [Self.a, Self.b, Self.c].map(\.uniqueIdentifier))
        #expect(items.map(\.section) == ["visible", "visible", "visible"])
    }

    @Test("T2: Same app lists an app's other Visible items in the bar's order")
    func sameAppInBarOrder() throws {
        let controller = try controller([:])
        let first = listingTile("m", x: 300, pid: 100_660)
        let second = listingTile("m", x: 100, pid: 100_660, instance: 1)
        let third = listingTile("m", x: 200, pid: 100_660, instance: 2)
        publish([.visible: [first, third, second]])

        let siblings = sameApp(first, controller)
        #expect(siblings.map(\.item.uniqueIdentifier) == [second, third].map(\.uniqueIdentifier))
        #expect(siblings.map(\.section) == [.visible, .visible])
    }

    // MARK: The set

    @Test("T3: a retained snapshot the published cache doesn't hold isn't listed, so the set is the one listed before")
    func retainedSnapshotIsNotListed() throws {
        let controller = try controller(["hidden": [Self.x.uniqueIdentifier, Self.h.uniqueIdentifier]])
        controller.retained[SectionLayoutRecord.key(Self.x.uniqueIdentifier)] = Self.x
        publish([.visible: [Self.a, Self.b], .hidden: [Self.h]])
        let listing = appState.itemManager.layoutListing(hider: controller, allowsAlwaysHidden: true)
        #expect(listing[.hidden].map(\.uniqueIdentifier).contains(Self.x.uniqueIdentifier), "the listing adds it back")

        let items = listItems(controller)
        #expect(items.map(\.id) == [Self.a, Self.b, Self.h].map(\.uniqueIdentifier))
    }

    @Test("The set: with a retained snapshot and Hidden locked, list-items lists the items listed before")
    func setUnderALock() throws {
        let controller = try controller(["hidden": [Self.x.uniqueIdentifier, Self.h.uniqueIdentifier]])
        controller.retained[SectionLayoutRecord.key(Self.x.uniqueIdentifier)] = Self.x
        publish([.visible: [Self.c, Self.a, Self.b], .hidden: [Self.h]])
        try lockHidden()

        let items = listItems(controller)
        #expect(Set(items.map(\.id)) == Set([Self.a, Self.b, Self.c].map(\.uniqueIdentifier)))
    }

    // MARK: Sections and repeats

    @Test("T4: an item assigned to Always Hidden reads hidden while that section is off, and alwaysHidden while it's on")
    func alwaysHiddenLabel() throws {
        let controller = try controller(["alwaysHidden": [Self.h.uniqueIdentifier]])
        publish([.visible: [Self.a], .hidden: [Self.h]])

        appState.settings.layout.enableAlwaysHiddenSection = false
        #expect(listItems(controller).map(\.section) == ["visible", "hidden"])
        appState.settings.layout.enableAlwaysHiddenSection = true
        #expect(listItems(controller).map(\.section) == ["visible", "alwaysHidden"])
        #expect(listItems(controller).map(\.id) == [Self.a, Self.h].map(\.uniqueIdentifier))
    }

    @Test("T5: an item caught mid-move in two sections is listed once")
    func repeatedItemListedOnce() throws {
        let controller = try controller([:])
        publish([.visible: [Self.a], .hidden: [Self.a]])

        let items = listItems(controller)
        #expect(items.map(\.id) == [Self.a.uniqueIdentifier])
    }

    @Test("T6: a locked section's items are listed by neither list-items nor Same app")
    func lockedSectionIsScreened() throws {
        let sibling = listingTile("a", x: 300, pid: 100_610, instance: 1)
        // A is assigned to Visible: an unassigned item would take its app's assigned sections and be screened with it.
        let controller = try controller([
            "visible": [Self.a.uniqueIdentifier], "hidden": [Self.h.uniqueIdentifier, sibling.uniqueIdentifier],
        ])
        publish([.visible: [Self.a], .hidden: [Self.h, sibling]])
        #expect(sameApp(Self.a, controller).map(\.item.uniqueIdentifier) == [sibling.uniqueIdentifier], "named while unlocked")
        try lockHidden()

        let items = listItems(controller)
        #expect(items.map(\.id) == [Self.a.uniqueIdentifier])
        #expect(sameApp(Self.a, controller).isEmpty)
    }
}
