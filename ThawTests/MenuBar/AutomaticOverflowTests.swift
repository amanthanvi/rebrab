//
//  AutomaticOverflowTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

@MainActor
@Suite("Temporary overflow and return", .scratchDefaults)
struct AutomaticOverflowTests {
    private let fixture = ListingFixture(prefix: "AutomaticOverflow")

    @Test("Overflow conceals only selected owners, maintains the Visible listing and never edits the record")
    func returnsInOrder() async throws {
        let context = ListingContext()
        let cache = fixture.cache(["a", "b", "c"])
        context.liveItems = cache[.visible]
        let controller = try fixture.controller(saved: ["visible": ["com.a:A", "com.b:B"]], context: context)
        let record = controller.record
        let items = [cache[.visible][0], cache[.visible][2]]
        #expect(controller.setAutomaticOverflow(items, on: listingDisplay))
        await controller.applyNow()
        #expect(controller.appliedPlan.hiddenApps == ["com.a", "com.c"])
        #expect(controller.roomConcealedIdentifiers == ["com.a:A", "com.c:C"])
        #expect(controller.automaticOverflow.identifiers(on: listingDisplay) == ["com.a:A", "com.c:C"])
        #expect(controller.automaticOverflow.identifiers(on: 2).isEmpty)
        #expect(controller.section(for: items[1]) == .visible)
        let partial = fixture.cache(["b"])
        let listed = RebrabMenuBarBackend().rebucket(partial, hider: controller, allowsAlwaysHidden: false)
        #expect(listingIDs(listed[.visible]) == ["com.a:A", "com.b:B", "com.c:C"])
        #expect(listed[.hidden].isEmpty)
        #expect(!controller.setAutomaticOverflow(items, on: listingDisplay))
        #expect(controller.setAutomaticOverflow([items[0]], on: listingDisplay))
        await controller.applyNow()
        #expect(controller.appliedPlan.hiddenApps == ["com.a"])
        #expect(controller.setOverflowHiddenIdentifiers([]))
        await controller.applyNow()
        #expect(controller.appliedPlan.hiddenApps.isEmpty)
        #expect(controller.roomConcealedIdentifiers.isEmpty)
        #expect(controller.record == record)
    }

    @Test("A presentation makes room for only its own lifetime and leaves other presentations intact")
    func borrowedRoom() async throws {
        let context = ListingContext()
        let items = fixture.cache(["a", "b", "c"])[.visible]
        context.liveItems = items
        let controller = try fixture.controller(saved: ["visible": listingIDs(items)], context: context)
        controller.setAutomaticOverflow([items[0]], on: listingDisplay)
        let first = controller.beginTemporaryItemReveal("com.a:A")
        controller.reserveOverflowRoom([items[1]], for: "com.a:A", token: first)
        let second = controller.beginTemporaryItemReveal("com.a:A")
        controller.reserveOverflowRoom([items[2]], for: "com.a:A", token: second)
        await controller.applyNow()
        #expect(controller.appliedPlan.hiddenApps == ["com.b", "com.c"])
        controller.endTemporaryItemReveal("com.a:A", token: first)
        await controller.applyNow()
        #expect(controller.appliedPlan.hiddenApps == ["com.c"])
        controller.endTemporaryItemReveal("com.a:A", token: second)
        await controller.applyNow()
        #expect(controller.appliedPlan.hiddenApps == ["com.a"])
    }

    @Test("No per-app override, sibling, Apple, or stale section assignment may be concealed")
    func protectedItems() async throws {
        let context = ListingContext()
        let items = fixture.cache(["a", "b", "c"])[.visible]
        context.liveItems = items
        let controller = try fixture.controller(saved: ["visible": ["com.a:A", "com.a:S", "com.b:B"], "hidden": ["com.c:C"]], context: context)
        controller.setAutomaticOverflow(items, on: listingDisplay)
        await controller.applyNow()
        #expect(controller.roomConcealedIdentifiers == ["com.b:B"])
        let hider = try #require(controller.hider as? ListingHider)
        hider.isPerApp = true
        await controller.applyNow()
        #expect(controller.roomConcealedIdentifiers.isEmpty)
        #expect(controller.appliedPlan.hiddenApps == ["com.c"])
        #expect(!AutomaticOverflow.canConceal("com.apple.foo:X", among: ["com.apple.foo:X"], own: []))
        #expect(!AutomaticOverflow.canConceal("com.x:X", among: ["com.x:X"], own: ["com.x"]))
    }

    @Test("A drag gives back overflow room and restores it on release. Display changes drop it entirely")
    func dragAndReconnect() async throws {
        let context = RevealRoomWiringTests.Context()
        let items = fixture.cache(["a", "b"])[.visible]
        context.liveItems = items
        context.savedSectionOrder = ["visible": listingIDs(items)]
        let controller = try RebrabSectionController(context: context, hider: ListingHider(), defaults: fixture.defaults(), ownBundleIDs: [])
        controller.setAutomaticOverflow([items[0]], on: listingDisplay)
        await controller.applyNow()
        #expect(controller.appliedPlan.hiddenApps == ["com.a"])
        context.gates.dragging = true
        controller.dragStarted()
        #expect(await controller.waitForApply(through: controller.applyTicket(), within: .seconds(2)))
        #expect(controller.appliedPlan.hiddenApps.isEmpty)
        context.gates.dragging = false
        controller.dragEnded()
        #expect(await controller.waitForApply(through: controller.applyTicket(), within: .seconds(2)))
        #expect(controller.appliedPlan.hiddenApps == ["com.a"])
        controller.endRoom(because: "display change")
        #expect(await controller.waitForApply(through: controller.applyTicket(), within: .seconds(2)))
        #expect(controller.appliedPlan.hiddenApps.isEmpty)
        #expect(controller.automaticOverflow.selected.isEmpty)
        #expect(controller.overflowSnapshots.isEmpty)
    }

    @Test("The leftmost items leave first, return in order, and leave a group intact")
    func budget() {
        let items = fixture.cache(["a", "b", "c"])[.visible]
        let order = listingIDs(items)
        let lane = OverflowBudget(items: items, savedOrder: order, groups: .empty)
        #expect(lane.selection(available: 72).isEmpty)
        #expect(listingIDs(lane.selection(available: 48)) == ["com.a:A"])
        #expect(listingIDs(lane.selection(available: 24)) == ["com.a:A", "com.b:B"])
        #expect(listingIDs(lane.selection(available: 71)) == ["com.a:A"])
        #expect(lane.selection(available: 80).isEmpty)
        let grouped = OverflowBudget(items: items, savedOrder: order, groups: .init(groups: [Array(order.prefix(2))]))
        #expect(listingIDs(grouped.selection(available: 48)) == ["com.a:A", "com.b:B"])
        let priority = OverflowBudget(items: items, savedOrder: Array(order.prefix(2)), groups: .empty)
        #expect(listingIDs(priority.selection(available: 48)) == ["com.c:C"])
    }

    @Test("A folded stack shortens the measured lane. Clearing it does not create false room")
    func heldDeficit() throws {
        let items = fixture.cache(["a", "b", "c"])[.visible]
        let order = listingIDs(items)
        let lane = OverflowBudget(items: items, savedOrder: order, groups: .empty)
        let display = OverflowDeficits.Display(id: 1, width: 1512)
        var deficits = OverflowDeficits()
        let first = lane.adjustedWidth(100, display: display, withheld: [], foldedWidths: [16], coveredWidth: 0, deficits: &deficits)
        #expect(listingIDs(lane.selection(available: first)) == ["com.a:A"])
        let held = lane.adjustedWidth(100, display: display, withheld: ["com.a:A"], foldedWidths: [], coveredWidth: 0, deficits: &deficits)
        #expect(held == first)
        let returned = lane.adjustedWidth(124, display: display, withheld: ["com.a:A"], foldedWidths: [], coveredWidth: 0, deficits: &deficits)
        #expect(lane.selection(available: returned).isEmpty)
        let external = lane.adjustedWidth(100, display: .init(id: 2, width: 1512), withheld: [], foldedWidths: [], coveredWidth: 0, deficits: &deficits)
        #expect(external == 100)
    }

    @Test("Preferences survive a reload without treating the obsolete switch as permission")
    func preferences() {
        Defaults.set(true, forKey: .enableMenuBarItemOverflow)
        let settings = LayoutSettings()
        settings.loadInitialState()
        #expect(!settings.enableMenuBarItemOverflow)
        settings.enableMenuBarItemOverflow = true
        settings.makeRoomForOverflow = false
        let restored = LayoutSettings()
        restored.loadInitialState()
        #expect(restored.enableMenuBarItemOverflow)
        #expect(!restored.makeRoomForOverflow)
    }
}
