//
//  CacheOrderCallerTests.swift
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

/// What reads the Layout listing and what reads the published cache.
/// On a scratch store: a Layout commit writes Defaults (a swap's memory of the user's moves, SwapController.noteLayoutCommit).
@MainActor
@Suite("The drawn-order projection never feeds an automatic path", .scratchDefaults, .barReadable)
struct CacheOrderCallerTests {
    /// A store of each test's own for its manager, so what it saves never reaches Rebrab's defaults or another
    /// test's (#217).
    private let suites = ScratchSuites(prefix: "CacheOrderCaller")

    private let fixture = ListingFixture(prefix: "CacheOrderCallerTests")

    private func explicitly(_ edit: () -> Void) { ExplicitLayoutEdit.perform(edit) }

    private func published(_ controller: RebrabSectionController, _ cache: MenuBarItemCache) -> MenuBarItemCache {
        RebrabMenuBarBackend().rebucket(cache, hider: controller, allowsAlwaysHidden: false)
    }

    /// Runs the settled mirror and the arrival comparison on the published cache of a settled bar that disagrees with the record,
    /// and says what they did.
    private func automaticPaths(_ controller: RebrabSectionController, _ cache: MenuBarItemCache, previousLive: Set<String>?) -> (record: [String], restore: [String]?, applying: Bool) {
        let defaults = suites.store()
        let manager = MenuBarItemManager(defaultsStore: defaults)
        manager.savedSectionOrder = ["visible": controller.sectionItemOrder[.visible] ?? []]
        let published = published(controller, cache)
        manager.lastMirroredLiveVisibleIdentifiers = previousLive
        let mirrored = manager.computeSectionOrder(from: published)
        let restore = manager.visibleOrderPreservedAcrossArrival(mirrored: mirrored, cache: published)
        manager.lastMirroredLiveVisibleIdentifiers = previousLive
        manager.mirrorSavedSectionOrderIfSettled(from: published, displays: [CGRect(x: 0, y: 0, width: 1920, height: 1080)], controller: controller)
        return (controller.sectionItemOrder[.visible] ?? [], restore, manager.authoredVisibleOrderPendingPhysicalApply)
    }

    @Test("On a settled bar that disagrees with the record, the mirror leaves the record alone and no arrival restore or apply is wanted")
    func automaticPathsStayInert() throws {
        struct Case {
            let name: String
            let record: [String]
            let frames: [String]
            let drawn: [String]
            var elsewhere: [String] = []
            var parkedFirst: String?
            var before: Set<String>?
        }
        let cases = [
            Case(name: "the bar draws another order", record: ["com.c:C", "com.x:X"], frames: ["x", "u", "c"], drawn: ["com.x:X", "com.u:U", "com.c:C"]),
            Case(name: "an unrecorded item sits between", record: ["com.a:A", "com.b:B"], frames: ["b", "u", "a"], drawn: ["com.b:B", "com.u:U", "com.a:A"]),
            Case(name: "a parked or switched-off item with a synthetic frame", record: ["com.a:A", "com.s:S", "com.b:B"], frames: ["a", "u", "b"], drawn: ["com.a:A", "com.u:U", "com.b:B"], elsewhere: ["com.s:S"], parkedFirst: "s"),
            Case(name: "a folded item unfolding, out of the recorded order", record: ["com.a:A", "com.b:B", "com.o:O"], frames: ["o", "b", "a"], drawn: ["com.o:O", "com.b:B", "com.a:A"], before: ["com.a:A", "com.b:B"]),
            Case(name: "a returning item arrives (⌘1)", record: ["com.c:C", "com.x:X"], frames: ["x", "c"], drawn: ["com.x:X", "com.c:C"], before: ["com.x:X"]),
        ]
        for scenario in cases {
            let controller = try fixture.controller(saved: ["visible": scenario.record])
            var cache = fixture.cache(scenario.frames)
            if let parked = scenario.parkedFirst { cache[.visible].insert(parkedTile(parked), at: 0) }
            fixture.observe(controller, cache, drawn: scenario.drawn, elsewhere: scenario.elsewhere)
            let result = automaticPaths(controller, cache, previousLive: scenario.before)
            #expect(result.record == scenario.record, "\(scenario.name): the record is unchanged")
            #expect(result.restore == nil, "\(scenario.name): no arrival restore is wanted")
            #expect(!result.applying, "\(scenario.name): no apply was scheduled")
        }
    }

    @Test("A Layout step commits the order Layout shows: the bar's order plus the edit, not the recorded item first")
    func layoutEditCommit() throws {
        let controller = try fixture.controller(saved: ["visible": ["com.c:C"]])
        let cache = fixture.cache(["a", "b", "c", "d", "e"])
        fixture.observe(controller, cache, drawn: ["com.a:A", "com.b:B", "com.c:C", "com.d:D", "com.e:E"])
        let shown = controller.layoutOrdered(published(controller, cache)[.visible], in: .visible, on: listingDisplay, isOverflowed: { _ in false })
        var stepped = shown
        let index = stepped.firstIndex { $0.title == "B" } ?? 0
        stepped.swapAt(index, index + 1)
        OverflowOrderPolicy.commitPaneOrder(stepped, moved: stepped.filter { $0.title == "B" }, previous: shown, section: .visible, controller: controller)
        #expect(controller.sectionItemOrder[.visible] == ["com.a:A", "com.c:C", "com.b:B", "com.d:D", "com.e:E"])
    }

    /// A manager whose published cache is `cache`, listed through `controller`.
    private func manager(_ controller: RebrabSectionController, _ cache: MenuBarItemCache) -> MenuBarItemManager {
        let manager = MenuBarItemManager(defaultsStore: suites.store())
        manager.itemCache = published(controller, cache)
        return manager
    }

    private func capture(_ manager: MenuBarItemManager, _ controller: RebrabSectionController) throws -> MenuBarLayoutSnapshot {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(ScratchDefaults.name("CacheOrderCaptureTests"), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        manager.authoredLayoutSourceOverride = AuthoredLayoutSource(sectionAssignment: controller.sectionAssignment, sectionItemOrder: controller.sectionItemOrder)
        return try ProfileManager(profilesDirectory: directory).captureCurrentLayout(from: manager, groups: .empty)
    }

    @Test("Sort (A–Z), a capture and Layout read one listing; A–Z on a drawn bar out of order sorts what Layout shows")
    func sortAndCaptureShareTheListing() throws {
        // The bar draws B, A, C (not alphabetical); the record has C only.
        let controller = try fixture.controller(saved: ["visible": ["com.c:C"]])
        let cache = fixture.cache(["b", "a", "c"])
        fixture.observe(controller, cache, drawn: ["com.b:B", "com.a:A", "com.c:C"])
        let manager = manager(controller, cache)
        try RulesController.$override.withValue(.init(controller: controller)) {
            let listing = manager.sortListing(in: .visible, controller: controller, allowsAlwaysHidden: false)
            #expect(listingIDs(listing) == ["com.b:B", "com.a:A", "com.c:C"])
            #expect(listingIDs(MenuBarItemAlphabeticalOrder.sorted(listing, groups: [], direction: .ascending)) == ["com.a:A", "com.b:B", "com.c:C"])
            #expect(listingIDs(manager.layoutListing(hider: controller, allowsAlwaysHidden: false)[.visible]) == listingIDs(listing), "Layout's inventory is the same call")
            let snapshot = try capture(manager, controller)
            #expect(snapshot.itemOrder?[MenuBarSectionName.visible.rawValue] == ["com.b:B", "com.a:A", "com.c:C"], "the bar's order, not C first")
            let target = try fixture.controller(saved: [:])
            target.applyProfileLayout(itemSectionMap: snapshot.itemSectionMap ?? [:], itemOrder: snapshot.itemOrder ?? [:])
            #expect(target.sectionItemOrder[.visible] == ["com.b:B", "com.a:A", "com.c:C"])
        }
    }

    @Test("A capture taken before a section change reaches the published cache uses the current membership")
    func captureUsesCurrentMembership() throws {
        let context = ListingContext()
        let cache = fixture.cache(["a", "b", "c"])
        context.liveItems = cache[.visible]
        let controller = try fixture.controller(saved: ["visible": ["com.a:A", "com.b:B", "com.c:C"]], context: context)
        fixture.observe(controller, cache, drawn: ["com.a:A", "com.b:B", "com.c:C"])
        let manager = manager(controller, cache)
        // B goes to Hidden; no scan has published that yet, so the published cache still lists it Visible.
        explicitly { controller.setSection(.hidden, identifier: "com.b:B") }
        #expect(manager.itemCache[.visible].count == 3)
        try RulesController.$override.withValue(.init(controller: controller)) {
            let snapshot = try capture(manager, controller)
            let order = snapshot.itemOrder ?? [:]
            #expect(order[MenuBarSectionName.visible.rawValue] == ["com.a:A", "com.c:C"], "captured \(order)")
            #expect(order[MenuBarSectionName.hidden.rawValue] == ["com.b:B"], "captured \(order)")
        }
    }

    @Test("[X] plus C: C goes away, X is moved on the bar, C comes back; Layout lists the bar's order, then a sort and a capture commit it")
    func recordedPlusReturningItem() throws {
        let context = ListingContext()
        let start = fixture.cache(["u", "c", "x"])
        context.liveItems = start[.visible]
        let controller = try fixture.controller(saved: ["visible": ["com.x:X"]], context: context)
        fixture.observe(controller, start, drawn: ["com.u:U", "com.c:C", "com.x:X"])
        explicitly {
            controller.setSection(.hidden, identifier: "com.c:C")
            controller.setSection(.visible, identifier: "com.c:C")
        }
        // While C was away X was ⌘-dragged left of C's old slot: the bar now draws X, U, C.
        let after = fixture.cache(["x", "u", "c"])
        context.liveItems = after[.visible]
        fixture.observe(controller, after, drawn: ["com.x:X", "com.u:U", "com.c:C"])
        fixture.clock.advance(60)
        let manager = manager(controller, after)
        try RulesController.$override.withValue(.init(controller: controller)) {
            #expect(listingIDs(manager.sortListing(in: .visible, controller: controller, allowsAlwaysHidden: false)) == ["com.x:X", "com.u:U", "com.c:C"], "Layout lists the bar")
            let captured = try capture(manager, controller)
            #expect(captured.itemOrder?[MenuBarSectionName.visible.rawValue] == ["com.x:X", "com.u:U", "com.c:C"])
        }
        let result = automaticPaths(controller, after, previousLive: Set(after[.visible].map(\.uniqueIdentifier)))
        #expect(result.record == controller.sectionItemOrder[.visible] ?? [])
        #expect(result.restore == nil)
    }

    @Test("A mixed group (one recorded, one not) goes out and back through group assignment and undo in the drawn order, together or one by one")
    func mixedGroupThroughTheController() throws {
        // The bar draws C, U, A; the record says A, C; U was never assigned.
        for returning in [["both"], ["u", "a"], ["a", "u"]] {
            let context = ListingContext()
            let bar = fixture.cache(["c", "u", "a"])
            context.liveItems = bar[.visible]
            let controller = try fixture.controller(saved: ["visible": ["com.a:A", "com.c:C"]], context: context)
            fixture.observe(controller, bar, drawn: ["com.c:C", "com.u:U", "com.a:A"])
            let u = bar[.visible][1], a = bar[.visible][2]
            explicitly { _ = controller.assignGroup([u, a], to: .hidden, atomically: false) }
            #expect(controller.sectionItemOrder[.visible] == ["com.c:C"])
            explicitly {
                switch returning.first {
                case "both": _ = controller.assignGroup([u, a], to: .visible, atomically: false)
                default: for name in returning { controller.setSection(.visible, identifier: name == "u" ? u.uniqueIdentifier : a.uniqueIdentifier) }
                }
            }
            #expect(controller.sectionItemOrder[.visible] == ["com.c:C", "com.u:U", "com.a:A"], "returning \(returning)")
        }
    }

    @Test("A group change the user made adopts the drawn order before the gather; a profile's groups don't, even when a user's edit shares the batch")
    func groupEditsAdoptOnlyForTheUser() throws {
        let bar = fixture.cache(["c", "a"])
        let items = bar[.visible]
        let profile = MenuBarItemGroupManager(defaults: try fixture.defaults())
        profile.createGroup(name: "G", items: items)
        let set = profile.snapshot()
        func setup() throws -> (RebrabSectionController, MenuBarItemManager, MenuBarItemGroupManager) {
            let controller = try fixture.controller(saved: ["visible": ["com.a:A", "com.c:C"]])
            fixture.observe(controller, bar, drawn: ["com.c:C", "com.a:A"])
            return (controller, MenuBarItemManager(defaultsStore: suites.store()), MenuBarItemGroupManager(defaults: try fixture.defaults()))
        }
        // A profile apply that changes only the groups: the bar may have been shuffled by macOS, and nobody arranged it.
        var (controller, manager, groups) = try setup()
        groups.apply(set)
        manager.startGroupEdit(on: controller, groups: groups)
        #expect(controller.sectionItemOrder[.visible] == ["com.a:A", "com.c:C"])
        // The flag is cleared by the pass; a user's createGroup after it adopts.
        groups.apply(.empty)
        _ = groups.takeProfileApplyFlag()
        groups.createGroup(name: "G", items: items)
        manager.startGroupEdit(on: controller, groups: groups)
        #expect(controller.sectionItemOrder[.visible] == ["com.c:C", "com.a:A"], "the user's edit starts from what Layout lists")
        // One batch holding both counts as a profile apply.
        (controller, manager, groups) = try setup()
        groups.createGroup(name: "G", items: items)
        groups.apply(.empty)
        groups.apply(set)
        manager.startGroupEdit(on: controller, groups: groups)
        #expect(controller.sectionItemOrder[.visible] == ["com.a:A", "com.c:C"])
        // A no-op apply leaves no flag behind to suppress a later edit.
        (controller, manager, groups) = try setup()
        groups.apply(.empty)
        groups.createGroup(name: "G", items: items)
        manager.startGroupEdit(on: controller, groups: groups)
        #expect(controller.sectionItemOrder[.visible] == ["com.c:C", "com.a:A"])
    }
}
