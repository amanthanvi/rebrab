//
//  ItemPickerLayoutOrderTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// #390's follow-up: Open Menu Bar Item's picker (`MenuBarItemEntityQuery`) suggests items in Layout's order
/// (`DisplayedItemInventory.listedItems`), as `list-items` and List Menu Bar Items list them. Its rules stay as they were:
/// suggestions are screened and resolution isn't, only items a press can act on, no section, and a screened item keeps only
/// its ID. The ids are the ones before, as sets: every test pins that against the old reads, the suggestions'
/// `unlockedItems(managedItems)` and the resolution's `managedItems`, both user-actionable. If either set ever changes, the
/// change is no longer only an order, and it goes back to the held tier.
///
/// Every app has its own PID, and none is a running process (they're ≥ 100000).
@MainActor
@Suite("Open Menu Bar Item's picker suggests in Layout's order", .serialized, .scratchDefaults)
struct ItemPickerLayoutOrderTests {
    private let fixture = ListingFixture(prefix: "ItemPickerLayoutOrder")
    /// Its own defaults store, so the app state's records never reach Rebrab's defaults or another test's (#217).
    private let suites = ScratchSuites(prefix: "ItemPickerLayoutOrderState")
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

    private static let a = tile("a", x: 100, pid: 100_710)
    private static let b = tile("b", x: 140, pid: 100_720)
    private static let c = tile("c", x: 180, pid: 100_730)
    private static let h = tile("h", x: 220, pid: 100_740)
    /// Retained only: its key is assigned to Hidden, and the published cache doesn't hold it.
    private static let x = tile("x", x: 260, pid: 100_750)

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

    /// A gate of its own with Hidden locked, reading the app's section controller's record.
    private func lockHidden() throws {
        let gate = try RevealGate(defaults: fixture.defaults(), observesSystem: false)
        gate.attach(appState.menuBarManager)
        gate.settings.setLocks(true, .hidden)
        appState.menuBarManager.revealGate = gate
    }

    /// The picker's suggestions and what it resolves for identifiers, read as Shortcuts reads them: trusted, against this
    /// app state, with controller as the rules controller.
    private func picker(
        _ controller: RebrabSectionController,
        resolving identifiers: [String] = []
    ) async throws -> (suggested: [MenuBarItemEntity], resolved: [MenuBarItemEntity]) {
        let previous = IntentAppState.provider
        IntentAppState.provider = { [appState] in appState }
        defer { IntentAppState.provider = previous }
        let query = MenuBarItemEntityQuery()
        return try await ThawIntentError.$trustOverride.withValue(true) {
            try await RulesController.$override.withValue(.init(controller: controller)) {
                try await (query.suggestedEntities(), query.entities(for: identifiers))
            }
        }
    }

    /// The suggestions' ids before #390's follow-up, as a set: the published cache's items, screened, user-actionable.
    private var suggestedBefore: Set<String> {
        let gate = appState.menuBarManager.revealGate
        return Set(gate.unlockedItems(appState.itemManager.managedItems).filter(\.isUserActionable).map(\.uniqueIdentifier))
    }

    /// The ids `entities(for:)` resolved before, as a set: the published cache's user-actionable items among identifiers.
    private func resolvedBefore(_ identifiers: [String]) -> Set<String> {
        Set(appState.itemManager.managedItems.filter(\.isUserActionable).map(\.uniqueIdentifier)).intersection(identifiers)
    }

    @Test("P1: the suggestions are in the bar's order, not managedItems', and the same ids, as is the resolution")
    func suggestionsInBarOrder() async throws {
        let controller = try controller([:])
        // Stored as a walk leaves an unassigned Visible item: not left to right.
        publish([.visible: [Self.c, Self.a, Self.b]])
        let all = [Self.a, Self.b, Self.c].map(\.uniqueIdentifier)
        let (suggested, resolved) = try await picker(controller, resolving: all)

        #expect(appState.itemManager.managedItems.map(\.uniqueIdentifier) == [Self.c, Self.a, Self.b].map(\.uniqueIdentifier))
        #expect(suggested.map(\.id) == all)
        #expect(Set(suggested.map(\.id)) == suggestedBefore)
        #expect(Set(resolved.map(\.id)) == resolvedBefore(all))
    }

    @Test("P2: Hidden locked, with a retained snapshot: suggestions leave Hidden out, resolution screens it, both sets as before")
    func lockedSectionSets() async throws {
        let controller = try controller([
            "visible": [Self.a.uniqueIdentifier], "hidden": [Self.h.uniqueIdentifier, Self.x.uniqueIdentifier],
        ])
        controller.retained[SectionLayoutRecord.key(Self.x.uniqueIdentifier)] = Self.x
        publish([.visible: [Self.c, Self.a, Self.b], .hidden: [Self.h]])
        try lockHidden()
        let asked = [Self.a, Self.b, Self.c, Self.h, Self.x].map(\.uniqueIdentifier)
        let (suggested, resolved) = try await picker(controller, resolving: asked)

        #expect(suggested.map(\.id) == [Self.a, Self.b, Self.c].map(\.uniqueIdentifier))
        #expect(Set(suggested.map(\.id)) == suggestedBefore)
        #expect(Set(resolved.map(\.id)) == resolvedBefore(asked), "H resolves, X (never published) doesn't")
        let screened = try #require(resolved.first { $0.id == Self.h.uniqueIdentifier })
        #expect(screened.name == String(localized: "A menu bar item in a locked section"))
        #expect(screened.section == nil)
        #expect(screened.bundleIdentifier == nil)
    }

    @Test("P5: during Zen the suggestions are Visible's only, since any program can raise the picker; resolution is unchanged")
    func zenSuggestsVisibleOnly() async throws {
        let controller = try controller(["visible": [Self.a.uniqueIdentifier], "hidden": [Self.h.uniqueIdentifier]])
        publish([.visible: [Self.a], .hidden: [Self.h]])
        let asked = [Self.a, Self.h].map(\.uniqueIdentifier)
        appState.menuBarManager.toggleZenMode()
        defer { appState.menuBarManager.toggleZenMode() }
        let (suggested, resolved) = try await picker(controller, resolving: asked)

        #expect(suggested.map(\.id) == [Self.a.uniqueIdentifier], "no hidden item's name is listed")
        #expect(Set(resolved.map(\.id)) == resolvedBefore(asked), "a saved shortcut still resolves its item, and its open is refused")
    }

    @Test("P3: a picker entity names no section, even for an unscreened item in a section")
    func noSection() async throws {
        let controller = try controller(["hidden": [Self.h.uniqueIdentifier]])
        publish([.visible: [Self.a], .hidden: [Self.h]])
        let (suggested, _) = try await picker(controller)

        #expect(suggested.map(\.id) == [Self.a, Self.h].map(\.uniqueIdentifier))
        #expect(suggested.allSatisfy { $0.section == nil })
        #expect(!suggested.contains { $0.name == String(localized: "A menu bar item in a locked section") }, "neither is screened")
    }

    @Test("P4: an item caught mid-move in two sections is suggested once, and the ids are the ones before")
    func repeatedItemOnce() async throws {
        let controller = try controller([:])
        publish([.visible: [Self.a], .hidden: [Self.a]])
        let (suggested, resolved) = try await picker(controller, resolving: [Self.a.uniqueIdentifier])

        #expect(suggested.map(\.id) == [Self.a.uniqueIdentifier])
        #expect(resolved.map(\.id) == [Self.a.uniqueIdentifier])
        #expect(Set(suggested.map(\.id)) == suggestedBefore)
    }
}
