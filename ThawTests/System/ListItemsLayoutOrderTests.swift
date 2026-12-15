//
//  ListItemsLayoutOrderTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// #390: `rebrab://list-items` and Layout's "Same app" list in Layout's order and sections (`DisplayedItemInventory`), not in
/// `managedItems`' order. The items listed are the ones listed before, as a set: every test here pins that against the old read
/// (`unlockedItems(managedItems)`, user-actionable). If the set ever changes, the change is no longer only an order, and it goes
/// back to the held tier.
///
/// Every app has its own PID, and none is a running process (they're ≥ 100000).
@MainActor
@Suite("list-items and Same app list in Layout's order", .serialized, .scratchDefaults)
struct ListItemsLayoutOrderTests {
    private let fixture = ListingFixture(prefix: "ListItemsLayoutOrder")
    /// Its own defaults store, so the app state's records never reach Rebrab's defaults or another test's (#217).
    private let suites = ScratchSuites(prefix: "ListItemsLayoutOrderState")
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

    private static let a = tile("a", x: 100, pid: 100_610)
    private static let b = tile("b", x: 140, pid: 100_620)
    private static let c = tile("c", x: 180, pid: 100_630)
    private static let h = tile("h", x: 220, pid: 100_640)
    /// Retained only: its key is assigned to Hidden, and the published cache doesn't hold it.
    private static let x = tile("x", x: 260, pid: 100_650)

    /// A controller with this record, made the app's section controller and the rules controller the listing reads.
    private func controller(_ saved: [String: [String]]) throws -> RebrabSectionController {
        let controller = try fixture.controller(saved: saved)
        controller.ownerlessInputs.running = nil
        appState.menuBarManager.sectionController = controller
        return controller
    }

    private func publish(_ sections: [MenuBarSectionName: [MenuBarItem]]) {
        var cache = MenuBarItemCache(displayID: listingDisplay)
        for (section, items) in sections {
            cache[section] = items
        }
        appState.itemManager.itemCache = cache
    }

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

    /// What list-items listed before #390, as a set: the published cache's items, screened, user-actionable.
    private var listedBefore: Set<String> {
        let gate = appState.menuBarManager.revealGate
        return Set(gate.unlockedItems(appState.itemManager.managedItems).filter(\.isUserActionable).map(\.uniqueIdentifier))
    }

    /// A gate of its own with Hidden locked, reading the app's section controller's record.
    private func lockHidden() throws {
        let gate = try RevealGate(defaults: fixture.defaults(), observesSystem: false)
        gate.attach(appState.menuBarManager)
        gate.settings.setLocks(true, .hidden)
        appState.menuBarManager.revealGate = gate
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
        #expect(Set(items.map(\.id)) == listedBefore)
    }

    @Test("T2: Same app lists an app's other Visible items in the bar's order")
    func sameAppInBarOrder() throws {
        let controller = try controller([:])
        let first = Self.tile("m", x: 300, pid: 100_660)
        let second = Self.tile("m", x: 100, pid: 100_660, instance: 1)
        let third = Self.tile("m", x: 200, pid: 100_660, instance: 2)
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
        #expect(Set(items.map(\.id)) == listedBefore)
    }

    @Test("The set: with a retained snapshot and Hidden locked, list-items lists the items listed before")
    func setUnderALock() throws {
        let controller = try controller(["hidden": [Self.x.uniqueIdentifier, Self.h.uniqueIdentifier]])
        controller.retained[SectionLayoutRecord.key(Self.x.uniqueIdentifier)] = Self.x
        publish([.visible: [Self.c, Self.a, Self.b], .hidden: [Self.h]])
        try lockHidden()

        let items = listItems(controller)
        #expect(Set(items.map(\.id)) == listedBefore)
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
        #expect(Set(listItems(controller).map(\.id)) == listedBefore)
    }

    @Test("T5: an item caught mid-move in two sections is listed once")
    func repeatedItemListedOnce() throws {
        let controller = try controller([:])
        publish([.visible: [Self.a], .hidden: [Self.a]])

        let items = listItems(controller)
        #expect(items.map(\.id) == [Self.a.uniqueIdentifier])
        #expect(Set(items.map(\.id)) == listedBefore)
    }

    @Test("T6: a locked section's items are listed by neither list-items nor Same app")
    func lockedSectionIsScreened() throws {
        let sibling = Self.tile("a", x: 300, pid: 100_610, instance: 1)
        // A is assigned to Visible: an unassigned item would take its app's assigned sections and be screened with it.
        let controller = try controller([
            "visible": [Self.a.uniqueIdentifier], "hidden": [Self.h.uniqueIdentifier, sibling.uniqueIdentifier],
        ])
        publish([.visible: [Self.a], .hidden: [Self.h, sibling]])
        #expect(sameApp(Self.a, controller).map(\.item.uniqueIdentifier) == [sibling.uniqueIdentifier], "named while unlocked")
        try lockHidden()

        let items = listItems(controller)
        #expect(items.map(\.id) == [Self.a.uniqueIdentifier])
        #expect(Set(items.map(\.id)) == listedBefore)
        #expect(sameApp(Self.a, controller).isEmpty)
    }
}
