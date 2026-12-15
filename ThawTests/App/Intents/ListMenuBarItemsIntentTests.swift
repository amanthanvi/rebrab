//
//  ListMenuBarItemsIntentTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppIntents
import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// List Menu Bar Items (SET-021): what it lists, in which order, behind which locks, and the entity it returns. The app
/// state is never set up and its gate never observes the system, so nothing here reaches the real menu bar. The Menu Bar
/// Access path is `IntentDeputyTests`'.
@MainActor
@Suite("List Menu Bar Items", .serialized, .scratchDefaults)
struct ListMenuBarItemsIntentTests {
    private let fixture = ListingFixture(prefix: "ListMenuBarItems")
    private let suites = ScratchSuites(prefix: "ListMenuBarItemsState")
    private let script = RevealLockScript()
    private let clock = RevealLockClock()

    /// An app state whose published cache is walk bucketed by record, whose controller has read the bar drawing drawn,
    /// and whose reveal gate locks locking.
    @MainActor
    private struct World {
        let appState: AppState
        let controller: RebrabSectionController
        let gate: RevealGate

        /// What the intent lists, with controller as the rules controller, as it is in the app.
        func listed(only section: MenuBarSectionAppEnum? = nil) -> [MenuBarItemEntity] {
            RulesController.$override.withValue(.init(controller: controller)) {
                ListMenuBarItemsIntent.listed(appState: appState, only: section)
            }
        }
    }

    private func world(
        record: [String: [String]],
        walk: [MenuBarItem],
        drawn: [String] = [],
        elsewhere: [String] = [],
        alwaysHidden: Bool = true,
        locking: [MenuBarSectionName] = []
    ) throws -> World {
        let appState = AppState(defaultsStore: suites.store())
        appState.settings.layout.enableAlwaysHiddenSection = alwaysHidden
        let controller = try fixture.controller(saved: record)
        controller.ownerlessInputs.concealed = { [] }
        controller.ownerlessInputs.running = nil
        var cache = MenuBarItemCache(displayID: listingDisplay)
        cache[.visible] = walk
        fixture.observe(controller, cache, drawn: drawn, elsewhere: elsewhere)
        appState.itemManager.itemCache = RebrabMenuBarBackend().rebucket(cache, hider: controller, allowsAlwaysHidden: alwaysHidden)
        appState.menuBarManager.sectionController = controller
        let gate = try RevealLockFixture.gate(script, clock, RevealLockFixture.defaults(), locking: locking)
        appState.menuBarManager.revealGate = gate
        gate.attach(appState.menuBarManager)
        return World(appState: appState, controller: controller, gate: gate)
    }

    private static func pairs(_ entities: [MenuBarItemEntity]) -> [String] {
        entities.map { "\($0.id)@\($0.section?.rawValue ?? "-")" }
    }

    /// An item with no process, so its app is the one its identity names (#231): a known bundle identifier in any test.
    private static func ownerless(_ namespace: String, _ title: String, instance: Int = 0, x: CGFloat) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string(namespace), title: title, instanceIndex: instance),
            windowID: CGWindowID(x) + CGWindowID(instance) + 1,
            ownerPID: 0,
            sourcePID: nil,
            bounds: CGRect(x: x, y: 0, width: 24, height: 24),
            title: title,
            isOnScreen: true
        )
    }

    // MARK: T1, the order

    @Test("Each section is listed in the order Layout shows, not the cache's or the frames', and each item's section is its bucket (T1)")
    func layoutOrder() throws {
        // S is recorded but not drawn, with a parked frame (x = -1): Layout puts it after its recorded predecessor A.
        let walk = [parkedTile("s")] + ["a", "u", "b"].enumerated().map { listingTile($1, x: CGFloat($0) * 30 + 100) }
            + [listingTile("h", x: 300), listingTile("g", x: 330)]
        let world = try world(
            record: ["visible": ["com.a:A", "com.s:S", "com.b:B"], "hidden": ["com.h:H"], "alwaysHidden": ["com.g:G"]],
            walk: walk,
            drawn: ["com.a:A", "com.u:U", "com.b:B"],
            elsewhere: ["com.s:S", "com.h:H", "com.g:G"]
        )
        let listed = world.listed()
        #expect(Self.pairs(listed) == [
            "com.a:A@visible", "com.s:S@visible", "com.u:U@visible", "com.b:B@visible", "com.h:H@hidden", "com.g:G@alwaysHidden",
        ])
        // The fixture means something only while the other two orders differ from Layout's.
        let visible = Array(listed.prefix(4).map(\.id))
        #expect(world.appState.itemManager.itemCache[.visible].map(\.uniqueIdentifier) != visible, "the cache's own order differs")
        #expect(ListingFixture.stableByX(walk.filter { visible.contains($0.uniqueIdentifier) }) != visible, "the frames' order differs")
    }

    // MARK: T3, the screen by assignment

    @Test("With Always Hidden off and locked, an item assigned to it is listed nowhere, though its bucket is Hidden (T3)")
    func alwaysHiddenOffAndLocked() throws {
        let world = try world(
            record: ["hidden": ["com.h:H"], "alwaysHidden": ["com.g:G"]],
            walk: [listingTile("v", x: 100), listingTile("h", x: 300), listingTile("g", x: 330)],
            drawn: ["com.v:V"],
            elsewhere: ["com.h:H", "com.g:G"],
            alwaysHidden: false,
            locking: [.alwaysHidden]
        )
        #expect(world.appState.itemManager.itemCache[.hidden].map(\.uniqueIdentifier).contains("com.g:G"), "G sits in the Hidden bucket")
        #expect(Self.pairs(world.listed()) == ["com.v:V@visible", "com.h:H@hidden"])
        #expect(world.listed(only: .hidden).map(\.id) == ["com.h:H"])
    }

    @Test("An app with a locked item has its unassigned item left out too (T3)")
    func unassignedItemOfALockedApp() throws {
        let locked = Self.ownerless("com.p", "P1", x: 300)
        let loose = Self.ownerless("com.p", "P2", instance: 1, x: 130)
        let world = try world(
            record: ["hidden": [locked.uniqueIdentifier]],
            walk: [listingTile("v", x: 100), loose, locked],
            drawn: ["com.v:V", loose.uniqueIdentifier],
            elsewhere: [locked.uniqueIdentifier],
            locking: [.hidden]
        )
        #expect(world.gate.isScreened(loose.uniqueIdentifier), "the gate's rule, which the list keeps")
        #expect(world.listed().map(\.id) == ["com.v:V"])
    }

    @Test("A per-item reveal doesn't list an item in a locked section (T3)")
    func perItemRevealStillScreened() async throws {
        let world = try world(
            record: ["hidden": ["com.h:H"]],
            walk: [listingTile("v", x: 100), listingTile("h", x: 300)],
            drawn: ["com.v:V"],
            elsewhere: ["com.h:H"],
            locking: [.hidden]
        )
        let revealed = await world.gate.unlockingItem("com.h:H", origin: .request)
        #expect(revealed)
        #expect(world.gate.isOpenedItem(SectionLayoutRecord.key("com.h:H")), "the reveal is current")
        #expect(world.listed().map(\.id) == ["com.v:V"])
    }

    @Test("Every item is listed, past the snippet's twelve, and spacers aren't (T3)")
    func noCap() throws {
        let names = (0 ..< 14).map { "i\($0)" }
        let spacer = MenuBarItem(
            tag: MenuBarItemTag(namespace: .thaw, title: MenuBarSpacerManager.autosavePrefix + "1", instanceIndex: 0),
            windowID: 990,
            ownerPID: 100,
            sourcePID: 200,
            bounds: CGRect(x: 700, y: 0, width: 24, height: 24),
            title: nil,
            isOnScreen: true
        )
        let world = try world(record: [:], walk: names.enumerated().map { listingTile($1, x: CGFloat($0) * 30 + 100) } + [spacer])
        let listed = world.listed()
        #expect(listed.count == 14)
        #expect(listed.map(\.id) == names.map { "com.\($0):\($0.uppercased())" })
    }

    // MARK: T4, a locked item through the picker's query

    @Test("A saved item behind a lock resolves with the generic name and no section or app; unlocked, it has its app (T4)")
    func lockedItemThroughTheQuery() async throws {
        let item = Self.ownerless("com.example.locked", "L", x: 300)
        let world = try world(
            record: ["hidden": [item.uniqueIdentifier]],
            walk: [listingTile("v", x: 100), item],
            drawn: ["com.v:V"],
            elsewhere: [item.uniqueIdentifier],
            locking: [.hidden]
        )
        let query = MenuBarItemEntityQuery()
        let resolve = { () async throws -> MenuBarItemEntity? in
            try await ThawIntentError.$trustOverride.withValue(true) {
                try await withListAppState(world.appState) { try await query.entities(for: [item.uniqueIdentifier]).first }
            }
        }
        let screenedEntity = try await resolve()
        let screened = try #require(screenedEntity)
        #expect(screened.name == String(localized: "A menu bar item in a locked section"))
        #expect(screened.section == nil)
        #expect(screened.bundleIdentifier == nil)

        world.gate.setLock(false, .hidden)
        let openEntity = try await resolve()
        let open = try #require(openEntity)
        #expect(open.name == MenuBarItemDisplayName.displayName(for: item))
        #expect(open.bundleIdentifier == "com.example.locked")
        #expect(open.section == nil, "the picker says no section")
    }

    /// Review of #396, finding 6: the mapper is given a section, so a screen that kept it would show.
    @Test("A screened entity keeps only its ID and the generic name, even when its section is given (T4)")
    func screenedMapperDropsAGivenSection() {
        let item = Self.ownerless("com.example.locked", "L", x: 300)
        for section in MenuBarSectionName.allCases {
            let screened = MenuBarItemEntity.make(item, section: section, screened: true)
            #expect(screened.id == item.uniqueIdentifier)
            #expect(screened.name == String(localized: "A menu bar item in a locked section"))
            #expect(screened.section == nil, "\(section) is dropped")
            #expect(screened.bundleIdentifier == nil)
            let open = MenuBarItemEntity.make(item, section: section, screened: false)
            #expect(open.section == MenuBarSectionAppEnum(section))
            #expect(open.bundleIdentifier == "com.example.locked")
        }
    }

    // MARK: T8, the entity

    @Test("The entity stores exactly its id, name, section and bundle identifier, and the query offers no search or index (T8)")
    func entityShape() {
        let labels = Set(Mirror(reflecting: MenuBarItemEntity(id: "a", name: "A")).children.compactMap(\.label))
        #expect(labels == ["id", "_name", "_section", "_bundleIdentifier"])
        let query: Any = MenuBarItemEntityQuery()
        #expect(!(query is any EnumerableEntityQuery))
        #expect(!(query is any EntityStringQuery))
        #expect(!(query is any EntityPropertyQuery))
        #expect(!(MenuBarItemEntity.self as Any.Type is any IndexedEntity.Type))
    }

    // MARK: T10, not ready

    @Test("Before the first read is published, the action says so and never asks (T10)")
    func notReadYet() throws {
        let appState = AppState(defaultsStore: suites.store())
        let grants = SettingsURIDeputyGrants()
        var asked = 0
        let error = ThawIntentError.$trustOverride.withValue(true) {
            withIntentAppStateNow(appState) {
                #expect(throws: ThawIntentError.self) {
                    try ListMenuBarItemsIntent.list(only: nil, grants: grants, session: .open) {
                        asked += 1
                        return true
                    }
                }
            }
        }
        #expect(error == .menuBarNotReadYet)
        #expect(asked == 0)
    }

    // MARK: T12, the section values

    @Test("The section values are the section names, and the filter keeps one section; a locked one gives nothing (T12)")
    func sectionValues() throws {
        #expect(MenuBarSectionAppEnum.allCases.map(\.rawValue) == ["visible", "hidden", "alwaysHidden"])
        #expect(MenuBarSectionAppEnum.allCases.map(\.name) == MenuBarSectionName.allCases)
        #expect(MenuBarSectionName.allCases.map { MenuBarSectionAppEnum($0).name } == MenuBarSectionName.allCases)
        let world = try world(
            record: ["hidden": ["com.h:H"], "alwaysHidden": ["com.g:G"]],
            walk: [listingTile("v", x: 100), listingTile("h", x: 300), listingTile("g", x: 330)],
            drawn: ["com.v:V"],
            elsewhere: ["com.h:H", "com.g:G"],
            locking: [.alwaysHidden]
        )
        #expect(Self.pairs(world.listed(only: .visible)) == ["com.v:V@visible"])
        #expect(Self.pairs(world.listed(only: .hidden)) == ["com.h:H@hidden"])
        #expect(world.listed(only: .alwaysHidden).isEmpty)
    }

    /// Review of #396, finding 6: the Always Hidden filter keeps that section's items when it isn't locked.
    @Test("Unlocked, the Always Hidden filter lists Always Hidden's items and nothing else (T12)")
    func alwaysHiddenFilterLists() throws {
        let world = try world(
            record: ["hidden": ["com.h:H"], "alwaysHidden": ["com.g:G"]],
            walk: [listingTile("v", x: 100), listingTile("h", x: 300), listingTile("g", x: 330)],
            drawn: ["com.v:V"],
            elsewhere: ["com.h:H", "com.g:G"]
        )
        #expect(Self.pairs(world.listed(only: .alwaysHidden)) == ["com.g:G@alwaysHidden"])
    }
}

extension ListingFixture {
    /// The items' identifiers by their frames' leading edge: the order an x sort would give.
    @MainActor
    static func stableByX(_ items: [MenuBarItem]) -> [String] {
        RebrabSectionController.stableByLeadingEdge(items).map(\.uniqueIdentifier)
    }
}

/// Runs body with the intents reading appState instead of the live one.
@MainActor
private func withListAppState<T>(_ appState: AppState?, _ body: () async throws -> T) async rethrows -> T {
    let previous = IntentAppState.provider
    IntentAppState.provider = { appState }
    defer { IntentAppState.provider = previous }
    return try await body()
}

/// The same, for a body that doesn't wait.
@MainActor
func withIntentAppStateNow<T>(_ appState: AppState?, _ body: () throws -> T) rethrows -> T {
    let previous = IntentAppState.provider
    IntentAppState.provider = { appState }
    defer { IntentAppState.provider = previous }
    return try body()
}

extension IntentDeputy.Session {
    /// Unlocked and at the console: a dialog could be answered.
    @MainActor
    static var open: Self {
        Self(isLocked: { false }, isOnConsole: { true })
    }
}
