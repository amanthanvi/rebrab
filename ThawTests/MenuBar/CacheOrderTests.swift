//
//  CacheOrderTests.swift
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

/// On a scratch store: a Layout commit writes Defaults (a swap's memory of the user's moves, SwapController.noteLayoutCommit).
@MainActor
@Suite("Layout lists the Visible items as the bar draws them, and the published cache keeps the authored order", .scratchDefaults)
struct CacheOrderTests {
    private let fixture = ListingFixture(prefix: "CacheOrderTests")

    @Test("The published cache, which the mirror and the arrival comparison read, still lists the recorded item first, as on main")
    func publishedCacheIsAuthored() throws {
        let controller = try fixture.controller(saved: ["visible": ["com.c:C"]])
        let bar = fixture.cache(["a", "b", "c", "d", "e"])
        fixture.observe(controller, bar, drawn: ["com.a:A", "com.b:B", "com.c:C", "com.d:D", "com.e:E"])
        let published = RebrabMenuBarBackend().rebucket(bar, hider: controller, allowsAlwaysHidden: false)
        #expect(listingIDs(published[.visible]) == listingIDs(controller.ordered(bar[.visible], in: .visible)))
        #expect(published[.visible].first?.title == "C")
    }

    @Test("Until the bar is read, the only recorded Visible item keeps its place among the unrecorded ones, rather than going to the front")
    func lonelyRankedItemStaysPut() throws {
        let controller = try fixture.controller(saved: ["visible": ["com.c:C"]])
        #expect(fixture.listed(controller, fixture.cache(["a", "b", "c", "d", "e"])) == ["com.a:A", "com.b:B", "com.c:C", "com.d:D", "com.e:E"])
    }

    @Test("Several recorded items take their recorded order among the places they hold; the others stay where they are")
    func rankedAmongThemselves() throws {
        let controller = try fixture.controller(saved: ["visible": ["com.d:D", "com.b:B"]])
        #expect(fixture.listed(controller, fixture.cache(["a", "b", "c", "d", "e"])) == ["com.a:A", "com.d:D", "com.c:C", "com.b:B", "com.e:E"])
    }

    @Test("With nothing recorded the bar's order stands; a concealed section is listed as it is")
    func nothingRecorded() throws {
        let controller = try fixture.controller(saved: ["hidden": ["com.c:C", "com.a:A"]])
        #expect(fixture.listed(controller, fixture.cache(["a", "b", "c"])) == ["com.b:B"])
        var concealed = MenuBarItemCache(displayID: listingDisplay)
        concealed[.hidden] = [listingTile("a", x: 100), listingTile("b", x: 130), listingTile("c", x: 160)]
        let published = RebrabMenuBarBackend().rebucket(concealed, hider: controller, allowsAlwaysHidden: false)
        #expect(listingIDs(controller.layoutOrdered(published[.hidden], in: .hidden, on: listingDisplay, isOverflowed: { _ in false })) == listingIDs(published[.hidden]))
    }

    @Test("An item folded behind the overflow arrow takes no rank and no drawn item's place while the bar isn't known")
    func overflowedItemKeepsItsSlot() throws {
        let controller = try fixture.controller(saved: ["visible": ["com.a:A", "com.b:B", "com.o:O"]])
        let bar = fixture.cache(["u", "o", "a", "b"])
        let folded: (MenuBarItem) -> Bool = { ["U", "O"].contains($0.title ?? "") }
        #expect(fixture.listed(controller, bar, folded: folded) == ["com.o:O", "com.u:U", "com.a:A", "com.b:B"], "the stack takes recorded order among its own slots")
        #expect(fixture.listed(controller, bar) == ["com.u:U", "com.a:A", "com.b:B", "com.o:O"], "unfolded, O would take B's place")
        controller.setOverflowHiddenIdentifiers(["com.o:O"])
        #expect(fixture.listed(controller, bar) == ["com.u:U", "com.o:O", "com.a:A", "com.b:B"], "Rebrab's own fold too")
    }

    @Test("Folded items: settled, a recorded one stays beside its recorded neighbours; unknown, the stack takes recorded order")
    func foldedStack() throws {
        let controller = try fixture.controller(saved: ["visible": ["com.d1:D1", "com.s:S", "com.d2:D2"]])
        var bar = MenuBarItemCache(displayID: listingDisplay)
        bar[.visible] = [listingTile("w", x: 10), listingTile("s", x: 12), listingTile("f", x: 14), listingTile("d1", x: 100), listingTile("u", x: 130), listingTile("d2", x: 160)]
        let folded: (MenuBarItem) -> Bool = { ["W", "F", "S"].contains($0.title ?? "") }
        let places: ListingPlaces = ["com.d1:D1": .bar, "com.u:U": .bar, "com.d2:D2": .bar, "com.w:W": .overflow, "com.f:F": .overflow, "com.s:S": .overflow]
        controller.listing.read = { _ in BarRead(places: places, barFrame: listingBar) }
        controller.cacheDidPublish(bar)
        #expect(fixture.listed(controller, bar, folded: folded) == ["com.w:W", "com.f:F", "com.d1:D1", "com.s:S", "com.u:U", "com.d2:D2"])
        controller.listing.drawn = nil
        #expect(fixture.listed(controller, bar, folded: folded) == ["com.s:S", "com.w:W", "com.f:F", "com.d1:D1", "com.u:U", "com.d2:D2"])
    }

    @Test("Settled, the items the bar draws are listed in the order it draws them, whatever the record says")
    func settledListsAsDrawn() throws {
        // The bar draws X, U, C (X was dragged left of C's old slot while C was away); the record, after C returned, says C, X.
        let controller = try fixture.controller(saved: ["visible": ["com.c:C", "com.x:X"]])
        let bar = fixture.cache(["x", "u", "c"])
        #expect(fixture.listed(controller, bar) == ["com.c:C", "com.u:U", "com.x:X"], "the bar isn't read yet")
        fixture.observe(controller, bar, drawn: ["com.x:X", "com.u:U", "com.c:C"])
        #expect(fixture.listed(controller, bar) == ["com.x:X", "com.u:U", "com.c:C"])
        controller.listing.drawn = nil
        #expect(fixture.listed(controller, bar) == ["com.c:C", "com.u:U", "com.x:X"], "the bar can't be read: authored again")
    }

    @Test("A recorded item that isn't drawn is listed by its recorded neighbours, not at its frame (x = −1), and the others keep the bar's order")
    func undrawnRecordedItem() throws {
        // The real frame order: S is parked at x = −1, so it sorts first; A, U and B are drawn.
        var bar = fixture.cache(["a", "u", "b"])
        bar[.visible].insert(parkedTile("s"), at: 0)
        for (record, expected) in [
            (["com.a:A", "com.s:S", "com.b:B"], ["com.a:A", "com.s:S", "com.u:U", "com.b:B"]),
            (["com.s:S", "com.a:A", "com.b:B"], ["com.s:S", "com.a:A", "com.u:U", "com.b:B"]),
            (["com.a:A", "com.b:B", "com.s:S"], ["com.a:A", "com.u:U", "com.b:B", "com.s:S"]),
        ] {
            let controller = try fixture.controller(saved: ["visible": record])
            // The store places S nowhere (hidden), or on the bar though its frame is parked: neither draws it.
            for place in [MechanismPositionStore.BarPlace.hidden, .bar] {
                let places: ListingPlaces = ["com.a:A": .bar, "com.u:U": .bar, "com.b:B": .bar, "com.s:S": place]
                controller.listing.read = { _ in BarRead(places: places, barFrame: listingBar) }
                controller.cacheDidPublish(bar)
                #expect(fixture.listed(controller, bar) == expected, "record \(record), S placed \(place)")
            }
        }
    }

    @Test("A recorded item the store places in the overflow, with a frame on the bar, is not drawn either, and is listed by its neighbours")
    func foldedRecordedItem() throws {
        // F's frame is stacked on the arrow at the left, so it sorts first; the store places it in the overflow.
        let bar = fixture.cache(["f", "a", "u", "b"])
        let controller = try fixture.controller(saved: ["visible": ["com.a:A", "com.f:F", "com.b:B"]])
        let places: ListingPlaces = ["com.a:A": .bar, "com.u:U": .bar, "com.b:B": .bar, "com.f:F": .overflow]
        controller.listing.read = { _ in BarRead(places: places, barFrame: listingBar) }
        controller.cacheDidPublish(bar)
        #expect(fixture.listed(controller, bar) == ["com.a:A", "com.f:F", "com.u:U", "com.b:B"])
    }

    @Test("An item the read didn't place (it appeared since) is not drawn yet: recorded, it is listed by its neighbours")
    func newItemIsUncertain() throws {
        let controller = try fixture.controller(saved: ["visible": ["com.a:A", "com.n:N", "com.b:B"]])
        fixture.observe(controller, fixture.cache(["a", "b"]), drawn: ["com.a:A", "com.b:B"])
        // N appears on the bar at the far left, after the read.
        #expect(fixture.listed(controller, fixture.cache(["n", "a", "b"])) == ["com.a:A", "com.n:N", "com.b:B"])
    }

    @Test("The observation is of one display: a bar window of another display, no display, or another display's cache lists the authored order")
    func observationIsPerDisplay() throws {
        let items = fixture.cache(["a", "b"])[.visible]
        let places: ListingPlaces = ["com.a:A": .bar, "com.b:B": .bar]
        let bounds = { (id: CGDirectDisplayID) in id == 1 ? CGRect(x: 0, y: 0, width: 1000, height: 600) : CGRect(x: 1000, y: 0, width: 1000, height: 600) }
        let own = BarRead(places: places, barFrame: CGRect(x: 0, y: 0, width: 1000, height: 33))
        #expect(DrawnObservation.make(items: items, displayID: 1, read: own, displayBounds: bounds) != nil)
        #expect(DrawnObservation.make(items: items, displayID: 1, read: BarRead(places: places, barFrame: CGRect(x: 1000, y: 0, width: 1000, height: 33)), displayBounds: bounds) == nil, "the other display's bar")
        #expect(DrawnObservation.make(items: items, displayID: 1, read: BarRead(places: places, barFrame: nil), displayBounds: bounds) == nil)
        #expect(DrawnObservation.make(items: items, displayID: 1, read: nil, displayBounds: bounds) == nil)
        #expect(DrawnObservation.make(items: items, displayID: nil, read: own, displayBounds: bounds) == nil, "a cache with no display")
        // Drawn on display 1 but this cache is display 2's: the display-1 read isn't used.
        let controller = try fixture.controller(saved: ["visible": ["com.b:B", "com.a:A"]])
        controller.listing.drawn = DrawnObservation.make(items: items, displayID: 1, read: own, displayBounds: bounds)
        let published = RebrabMenuBarBackend().rebucket(fixture.cache(["a", "b"]), hider: controller, allowsAlwaysHidden: false)
        #expect(listingIDs(controller.layoutOrdered(published[.visible], in: .visible, on: 2, isOverflowed: { _ in false })) == ["com.b:B", "com.a:A"], "authored")
        #expect(listingIDs(controller.layoutOrdered(published[.visible], in: .visible, on: 1, isOverflowed: { _ in false })) == ["com.a:A", "com.b:B"], "drawn")
        #expect(listingIDs(controller.layoutOrdered(published[.visible], in: .visible, on: nil, isOverflowed: { _ in false })) == ["com.b:B", "com.a:A"], "no display")
    }

    @Test("A failed read isn't tried again for a second, and the bar is looked at on every accepted scan, whether or not the cache changed")
    func failedReadAndEqualCaches() throws {
        let controller = try fixture.controller(saved: [:])
        let bar = fixture.cache(["a", "b"])
        var signals = 0
        let subscription = controller.listingChanges.sink { signals += 1 }
        defer { subscription.cancel() }
        var reads = 0
        controller.listing.read = { _ in
            reads += 1
            guard reads > 1 else { return nil }
            return BarRead(places: ["com.a:A": .bar, "com.b:B": .bar], barFrame: listingBar)
        }
        controller.cacheDidPublish(bar)
        controller.cacheDidPublish(bar)
        #expect(reads == 1, "a failed read is not repeated within the second")
        #expect(controller.listing.drawn == nil)
        #expect(signals == 0)
        fixture.clock.advance(by: .seconds(2))
        // The bar can be read now, and the scan is of exactly the same cache.
        controller.cacheDidPublish(bar)
        #expect(reads == 2)
        #expect(controller.listing.drawn?.order == ["com.a:A", "com.b:B"])
        #expect(signals == 1, "views need the recovered order despite an unchanged item cache")
        controller.cacheDidPublish(bar)
        #expect(signals == 1, "the same observation needs no relist")
    }

    // MARK: An explicit edit waiting for the bar

    /// A controller whose bar draws X, U, C while the record says C, X.
    private func edited(pending: Bool = false) throws -> (RebrabSectionController, ListingContext, MenuBarItemCache) {
        let context = ListingContext()
        context.isOrderApplyPending = pending
        let controller = try fixture.controller(saved: ["visible": ["com.c:C", "com.x:X"], "hidden": ["com.h1:H1", "com.h2:H2"]], context: context)
        let bar = fixture.cache(["x", "u", "c"])
        fixture.observe(controller, bar, drawn: ["com.x:X", "com.u:U", "com.c:C"])
        return (controller, context, bar)
    }

    /// Runs an edit as the user's own, inside `ExplicitLayoutEdit`.
    private func explicitly(_ edit: () -> Void) { ExplicitLayoutEdit.perform(edit) }

    @Test("While an explicit Layout edit's apply is in flight, the authored order is listed, however long it takes; then the bar's again")
    func pendingFollowsTheApplyState() throws {
        let (controller, context, bar) = try edited(pending: true)
        var layoutChanges = 0, listingChanges = 0
        let subscriptions = [controller.layoutChanges.sink { layoutChanges += 1 }, controller.listingChanges.sink { listingChanges += 1 }]
        defer { subscriptions.forEach { $0.cancel() } }
        explicitly { controller.setSectionOrder(["com.c:C", "com.u:U", "com.x:X"], for: .visible) }
        #expect(controller.isAuthoredOrderPending)
        #expect(fixture.listed(controller, bar) == ["com.c:C", "com.u:U", "com.x:X"], "the edit's order")
        fixture.clock.advance(by: .seconds(10))
        #expect(controller.isAuthoredOrderPending, "an apply longer than the bridge")
        #expect(!controller.endPendingIfSettled())
        // The apply ends (or was refused): the flag clears, Layout is told, and what it lists then is the bar's.
        context.isOrderApplyPending = false
        let before = (layoutChanges, listingChanges)
        #expect(controller.endPendingIfSettled())
        #expect(listingChanges == before.1 + 1, "listingChanges tells the views to list again")
        #expect(layoutChanges == before.0, "layoutChanges, which calls drift correction off and reconciles the stand-ins, stays quiet")
        #expect(fixture.listed(controller, bar) == ["com.x:X", "com.u:U", "com.c:C"], "the bar's order")
    }

    @Test("When pending ends, the observation is taken again, so the first settled listing uses the bar after the apply")
    func observationAtCompletion() throws {
        let (controller, context, bar) = try edited(pending: true)
        explicitly { controller.setSectionOrder(["com.x:X", "com.c:C", "com.u:U"], for: .visible) }
        #expect(fixture.listed(controller, bar) == ["com.x:X", "com.c:C", "com.u:U"], "the edit's order while it is pending")
        // The apply ends with X off the bar, and no scan has been accepted since: the read made when pending ends says so.
        let places: ListingPlaces = ["com.u:U": .bar, "com.c:C": .bar, "com.x:X": .hidden]
        controller.listing.read = { _ in BarRead(places: places, barFrame: listingBar) }
        context.isOrderApplyPending = false
        fixture.clock.advance(by: .seconds(3))
        #expect(controller.endPendingIfSettled())
        #expect(fixture.listed(controller, bar) == ["com.u:U", "com.x:X", "com.c:C"], "X isn't drawn now: it is beside its recorded neighbour C, not first by its frame")
    }

    @Test("A flag that sticks is not believed for more than the limit")
    func pendingHasALimit() throws {
        let (controller, _, bar) = try edited(pending: true)
        explicitly { controller.setSectionOrder(["com.c:C", "com.u:U", "com.x:X"], for: .visible) }
        fixture.clock.advance(by: .seconds(31))
        #expect(!controller.isAuthoredOrderPending)
        #expect(fixture.listed(controller, bar) == ["com.x:X", "com.u:U", "com.c:C"])
    }

    @Test("With no apply scheduled, the authored order is listed only for the bridge after the commit")
    func pendingBridge() throws {
        let (controller, _, bar) = try edited()
        explicitly { controller.setSectionOrder(["com.c:C", "com.u:U", "com.x:X"], for: .visible) }
        #expect(fixture.listed(controller, bar) == ["com.c:C", "com.u:U", "com.x:X"])
        fixture.clock.advance(by: .seconds(1))
        #expect(controller.isAuthoredOrderPending)
        fixture.clock.advance(by: .seconds(2))
        #expect(!controller.isAuthoredOrderPending, "a store that ignored the edit: the record keeps it, the bar's order is listed")
        #expect(fixture.listed(controller, bar) == ["com.x:X", "com.u:U", "com.c:C"])
    }

    @Test("An edit that changes nothing, or only a Hidden reorder, makes nothing pending; a second edit restarts the bridge")
    func pendingOnlyForVisibleChanges() throws {
        let (controller, _, _) = try edited()
        explicitly { controller.setSectionOrder(["com.x:X", "com.c:C"], for: .visible) }
        #expect(controller.sectionItemOrder[.visible] == ["com.x:X", "com.c:C"])
        #expect(!controller.isAuthoredOrderPending, "the edit only put the record in the bar's order (X, C) and changed nothing itself")
        let order = controller.sectionItemOrder[.visible] ?? []
        explicitly { controller.setSectionOrder(order, for: .visible) }
        #expect(!controller.isAuthoredOrderPending, "the same order: no edit")
        #expect(controller.sectionItemOrder[.hidden] == ["com.h1:H1", "com.h2:H2"])
        explicitly { controller.setSectionOrder(["com.h2:H2", "com.h1:H1"], for: .hidden) }
        #expect(controller.sectionItemOrder[.hidden] == ["com.h2:H2", "com.h1:H1"], "a real Hidden reorder")
        #expect(!controller.isAuthoredOrderPending, "which doesn't change Visible")
        explicitly { controller.setSectionOrder(["com.c:C", "com.x:X"], for: .visible) }
        fixture.clock.advance(by: .seconds(1))
        explicitly { controller.setSectionOrder(["com.x:X", "com.c:C"], for: .visible) }
        fixture.clock.advance(by: .seconds(1))
        #expect(controller.isAuthoredOrderPending, "the second edit replaced the first: its bridge runs from its own commit")
        fixture.clock.advance(by: .seconds(2))
        #expect(!controller.isAuthoredOrderPending)
    }

    // MARK: Automatic callers

    @Test("An automatic caller (New Items, a stand-in, the takeover) captures no drawn slot, starts no bridge and no completion signal")
    func automaticCallersAreNotEdits() throws {
        // Published order [A, C]; the bar draws [C, A].
        let context = ListingContext()
        let bar = fixture.cache(["c", "u", "a"])
        context.liveItems = bar[.visible]
        let controller = try fixture.controller(saved: ["visible": ["com.a:A", "com.c:C"]], context: context)
        fixture.observe(controller, bar, drawn: ["com.c:C", "com.u:U", "com.a:A"])
        var signals = 0
        let subscription = controller.listingChanges.sink { signals += 1 }
        defer { subscription.cancel() }
        // U was never assigned; New Items puts it in Hidden and back to Visible, outside any explicit edit.
        controller.setSection(.hidden, identifier: "com.u:U")
        #expect(controller.record.departed?["com.u:U"] == nil, "no drawn slot is captured")
        controller.setSection(.visible, identifier: "com.u:U")
        #expect(!controller.isAuthoredOrderPending, "no bridge")
        #expect(controller.listing.visibleEditAt == nil)
        #expect(controller.sectionItemOrder[.visible]?.starts(with: ["com.a:A", "com.c:C"]) == true, "and the record is not taken from the bar's order")
        fixture.clock.advance(by: .seconds(5))
        #expect(!controller.endPendingIfSettled())
        #expect(signals == 0, "no completion signal")
        // The same entry points inside an explicit edit do adopt, capture and bridge.
        explicitly { controller.setSection(.hidden, identifier: "com.u:U") }
        #expect(controller.record.departed?["com.u:U"] != nil)
        #expect(controller.sectionItemOrder[.visible] == ["com.c:C", "com.a:A"], "the edit started from what Layout lists")
    }

    @Test("An explicit edit after a ⌘-drag starts from what Layout lists; a step in the pending window keeps the drag")
    func explicitEditStartsFromTheListing() throws {
        let controller = try fixture.controller(saved: ["visible": ["com.a:A", "com.c:C"], "hidden": ["com.h:H"]])
        let bar = fixture.cache(["c", "u", "a"])
        fixture.observe(controller, bar, drawn: ["com.c:C", "com.u:U", "com.a:A"])
        explicitly { controller.setSection(.visible, identifier: "com.h:H") }
        #expect(controller.isAuthoredOrderPending)
        #expect(fixture.listed(controller, bar) == ["com.c:C", "com.u:U", "com.a:A"], "the drag is kept")
        let shown = controller.layoutOrdered(RebrabMenuBarBackend().rebucket(bar, hider: controller, allowsAlwaysHidden: false)[.visible], in: .visible, on: listingDisplay, isOverflowed: { _ in false })
        var stepped = shown
        stepped.swapAt(0, 1)
        OverflowOrderPolicy.commitPaneOrder(stepped, moved: [shown[1]], previous: shown, section: .visible, controller: controller)
        let order = controller.sectionItemOrder[.visible] ?? []
        #expect((order.firstIndex(of: "com.c:C") ?? .max) < (order.firstIndex(of: "com.a:A") ?? .max))
    }

    // MARK: The slot an item takes

    @Test("A first ⌘2 then ⌘1 takes its slot from the drawn neighbours, and a parked item with a synthetic frame is not one")
    func slotIgnoresParkedItem() throws {
        let context = ListingContext()
        context.liveItems = [parkedTile("p")] + ["u", "c", "x"].enumerated().map { listingTile($1, x: CGFloat($0) * 30 + 100) }
        let controller = try fixture.controller(saved: ["visible": ["com.x:X", "com.p:P"]], context: context)
        var bar = fixture.cache(["u", "c", "x"])
        bar[.visible].insert(parkedTile("p"), at: 0)
        fixture.observe(controller, bar, drawn: ["com.u:U", "com.c:C", "com.x:X"], elsewhere: ["com.p:P"])
        explicitly {
            controller.setSection(.hidden, identifier: "com.c:C")
            controller.setSection(.visible, identifier: "com.c:C")
        }
        #expect(controller.sectionItemOrder[.visible] == ["com.c:C", "com.x:X", "com.p:P"], "before X, its drawn neighbour; not after P")
    }

    @Test("A second round trip, an item that was Visible by default while another is recorded, and a first-time batch all list where the bar draws them")
    func roundTripsListAsDrawn() throws {
        let context = ListingContext()
        let bar = fixture.cache(["a", "x", "g1", "g2", "d"])
        context.liveItems = bar[.visible]
        let controller = try fixture.controller(saved: ["visible": ["com.x:X"]], context: context)
        fixture.observe(controller, bar, drawn: ["com.a:A", "com.x:X", "com.g1:G1", "com.g2:G2", "com.d:D"])
        for _ in 0 ..< 2 {
            explicitly {
                controller.setSection(.hidden, identifier: "com.g2:G2")
                controller.setSection(.visible, identifier: "com.g2:G2")
            }
            fixture.clock.advance(by: .seconds(60))
            #expect(fixture.listed(controller, bar) == listingIDs(bar[.visible]))
        }
        for _ in 0 ..< 2 {
            explicitly {
                controller.setSection(.hidden, identifier: "com.g1:G1")
                controller.setSection(.visible, identifier: "com.g1:G1")
            }
        }
        fixture.clock.advance(by: .seconds(60))
        #expect(fixture.listed(controller, bar) == listingIDs(bar[.visible]))
    }

    @Test("The in-place ordering is stable for the items without a rank and handles an empty list")
    func pure() {
        #expect(RebrabSectionController.rankedInPlace([String](), rank: { _ in nil }).isEmpty)
        let ranks = ["x": 1, "y": 0]
        #expect(RebrabSectionController.rankedInPlace(["p", "x", "q", "y", "r"], rank: { ranks[$0] }) == ["p", "y", "q", "x", "r"])
        #expect(RebrabSectionController.rankedInPlace(["a", "b", "c", "d"], rank: { _ in 1 }) == ["a", "b", "c", "d"], "equal ranks keep their order")
    }

    @Test("A move gives slots only to assigned items, a profile keeps the slots it finds (#412), and a reset or remove forgets them")
    func departedStaysWithinTheRecord() {
        var record = SectionLayoutRecord(savedOrder: ["visible": ["com.a:A", "com.b:B", "com.c:C"]])
        record.setSection(.hidden, identifiers: ["com.b:B"])
        record.setSection(.alwaysHidden, identifiers: ["com.b:B", "com.c:C"])
        record.setSection(.visible, identifiers: ["com.a:A"], drawn: ["com.a:A"])
        let slotted = Set((record.departed ?? [:]).keys)
        #expect(slotted.isSubset(of: Set(record.assignment.keys)))
        record.remove("com.b:B")
        #expect(record.departed?["com.b:B"] == nil)
        #expect(record.departed?["com.c:C"]?[.visible] != nil)
        var applied = record
        applied.applyProfile(sectionMap: ["com.a:A": "visible"], itemOrder: ["visible": ["com.a:A"]])
        #expect(applied.departed == record.departed, "a profile keeps the return slots it finds, even of an item it leaves unassigned")
        applied.remove("com.c:C")
        #expect(applied.departed == nil)
        record.reset(to: [:])
        #expect(record.departed == nil)
    }
}
