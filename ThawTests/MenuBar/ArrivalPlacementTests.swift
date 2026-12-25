//
//  ArrivalPlacementTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-041: a new app's first icon goes to a New Items marker the user set, committed as the
/// user's edit with the icon its only moved item, and written to the bar under the one-key allowlist a swap's landing uses,
/// one placement at a time. The store's side, through the real writer, is OrderPassGuardTests' (its MB-SEC-041 extension).
@MainActor
@Suite("New items at the marker", .serialized, .scratchDefaults)
struct ArrivalPlacementTests {
    /// What a placement did, in order.
    @MainActor
    final class Log {
        var events: [String] = []
        var posted: [LayoutBarFeedbackCenter.Refusal] = []
        var uncommitted: [ArrivalPlacement.Commit] = []
        var scopes: [(explicit: Bool, moved: Set<String>, arriving: Set<String>, active: Bool)] = []
        /// What a test's own closure counts.
        var looks = 0
        /// The instants the user's moves were counted from.
        var instants: [ContinuousClock.Instant] = []
    }

    /// A placement environment that records what it is asked, with a marker right of com.a:A.
    static func environment(
        _ log: Log,
        blocker: @escaping @MainActor () -> String? = { nil },
        layoutApplying: @escaping @MainActor () -> Bool = { false },
        userOrdered: @escaping @MainActor (ContinuousClock.Instant) -> Bool = { _ in false },
        landing: @escaping @MainActor (String) async -> SwapLanding = { SwapLanding(confirmed: true, placed: [$0]) }
    ) -> ArrivalPlacement.Environment {
        ArrivalPlacement.Environment(
            blocker: blocker,
            layoutApplying: layoutApplying,
            markerIndex: { _, others in others.firstIndex(of: "com.a:A").map { $0 + 1 } },
            markerBeside: { _ in ArrivalPlacement.Beside(anchor: "com.a:A", rightOfAnchor: true) },
            commit: { identifier, section, index in
                log.events.append("commit \(identifier)")
                let before = ["com.a:A", "com.b:B", identifier]
                guard let at = index(NewIconArrivals.others(than: identifier, in: before)) else { return nil }
                let after = NewIconArrivals.order(placing: identifier, among: NewIconArrivals.others(than: identifier, in: before), at: at)
                log.scopes.append((ExplicitLayoutEdit.isActive, EditScope.moved, [], false))
                return ArrivalPlacement.Commit(section: section, before: before, after: after, identifier: identifier)
            },
            uncommit: { log.uncommitted.append($0) },
            userOrdered: userOrdered,
            writeVisible: { icon, _, _ in
                log.events.append("write \(icon)")
                return await landing(icon)
            },
            writeConcealed: { _ in
                let icon = SwapWriteScope.arriving.first ?? ""
                log.events.append("write \(icon)")
                log.scopes.append((ExplicitLayoutEdit.isActive, EditScope.moved, SwapWriteScope.arriving, SwapWriteScope.active))
                let landing = await landing(icon)
                landing.refused.forEach { SwapLandingReport.noteRefused($1, items: [$0]) }
                if landing.placed.contains(icon) { SwapLandingReport.noteWritten([icon]) }
                if landing.posted { SwapLandingReport.notePosted() }
                return landing.confirmed && !landing.placed.isEmpty
            },
            name: { _ in "Fixture" },
            post: { log.posted.append($0) },
            pause: { _ in await Task.yield() }
        )
    }

    private static func placement(_ identifier: String = "com.n:N", in section: MenuBarSectionName = .hidden) -> NewIconArrivals.Placement {
        NewIconArrivals.Placement(identifier: identifier, section: section, isNewApp: true)
    }

    // MARK: Who is placed

    @Test("Under Rebrab a new app's first icon is placed in Visible; a later icon of an app with Visible icons isn't, nor is either under Thaw's path")
    func whoIsPlacedInVisible() throws {
        var arrivals = try #require(NewIconArrivals.baseline(current: ["com.old:O"], known: [], saved: []))
        let placements = arrivals.placements(
            current: ["com.old:O", "com.old:O2", "com.new:N"],
            saved: ["com.old:O"],
            authored: { _ in .visible },
            newItemsSection: .visible,
            placesNewAppsInVisible: true
        )
        #expect(placements == [NewIconArrivals.Placement(identifier: "com.new:N", section: .visible, isNewApp: true)])
        var thaw = try #require(NewIconArrivals.baseline(current: ["com.old:O"], known: [], saved: []))
        #expect(thaw.placements(current: ["com.old:O", "com.new:N"], saved: [], authored: { _ in .visible }, newItemsSection: .visible).isEmpty)
    }

    @Test("A new app's icons arriving in one batch: only the first is its first icon; the others only join its section")
    func onlyTheFirstIconOfABatch() throws {
        for section in [MenuBarSectionName.hidden, .visible] {
            var arrivals = try #require(NewIconArrivals.baseline(current: ["com.old:O"], known: [], saved: []))
            let placements = arrivals.placements(
                current: ["com.old:O", "com.new:A", "com.new:B"],
                saved: [],
                authored: { _ in .visible },
                newItemsSection: section,
                placesNewAppsInVisible: true
            )
            #expect(placements.filter(\.isNewApp).map(\.identifier) == ["com.new:A"], "\(section): one first icon")
            let later = placements.filter { !$0.isNewApp }
            #expect(later.map(\.identifier) == (section == .visible ? [] : ["com.new:B"]), "\(section): the other is only assigned")
        }
    }

    @Test("A relaunch whose key storeHygiene removed, and whose record entry is gone, reads as new: placed only at a marker the user set")
    func hygieneRemovedReadsAsNew() throws {
        var arrivals = try #require(NewIconArrivals.baseline(current: ["com.a:A"], known: [], saved: []))
        let placements = arrivals.placements(current: ["com.a:A", "com.h:H"], saved: [], authored: { _ in .visible }, newItemsSection: .hidden)
        #expect(placements == [Self.placement("com.h:H")])
        let sorted = NewIconArrivals.dropPreexisting(placements, keysAtBaseline: ["status:com.a::A"]) { placement, keys in
            NewIconArrivals.wasThere(placement, key: nil, executable: "H", keysAtBaseline: keys)
        }
        #expect(sorted.new == placements, "no key of its app survived to say it was there")
    }

    @Test("The follower routes a first icon to the marker under Rebrab, to the New Items slot under Thaw's path, and a later icon nowhere")
    func followerRoutes() throws {
        let fixture = ListingFixture(prefix: "ArrivalPlacementTests")
        let rebrab = try fixture.controller(saved: [:])
        let thaw = RecordingSectionController(order: [:])
        let later = NewIconArrivals.Placement(identifier: "com.n:N", section: .hidden, isNewApp: false)
        guard case let .marker(routed) = NewIconSectionFollower.route(Self.placement(), under: rebrab) else {
            Issue.record("a first icon under Rebrab goes to the marker")
            return
        }
        #expect(routed === rebrab)
        guard case .newItemsSlot = NewIconSectionFollower.route(Self.placement(), under: thaw) else {
            Issue.record("a first icon under Thaw's path goes to the slot")
            return
        }
        guard case .assignment = NewIconSectionFollower.route(later, under: rebrab) else {
            Issue.record("a later icon is only assigned")
            return
        }
        #expect(NewIconSectionFollower.placesNewAppsInVisible(under: rebrab) && !NewIconSectionFollower.placesNewAppsInVisible(under: thaw))
    }

    @Test("The follower's place enqueues a first icon under Rebrab with the live environment; a later icon or Thaw's path enqueues nothing")
    func followerPlaceEnqueues() async throws {
        let profiles = FileManager.default.temporaryDirectory.appending(path: "ArrivalPlacementTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: profiles) }
        let appState = ProfileManager.$directoryOverride.withValue(profiles) { AppState() }
        let rebrab = try ListingFixture(prefix: "ArrivalPlacementTests").controller(saved: [:])
        let thaw = RecordingSectionController(order: [:])
        var enqueued: [String] = [], slotted: [String] = []
        var live: ArrivalPlacement.Environment?
        func place(_ placement: NewIconArrivals.Placement, under controller: any MenuBarSectionControlling) {
            NewIconSectionFollower.place(placement, appState: appState, controller: controller, enqueue: {
                enqueued.append($0.identifier)
                live = $1
            }, slot: { placement, _, _ in slotted.append(placement.identifier) })
        }
        place(Self.placement(), under: rebrab)
        #expect(enqueued == ["com.n:N"] && slotted.isEmpty, "a first icon under Rebrab goes to the queue")
        place(NewIconArrivals.Placement(identifier: "com.m:M", section: .hidden, isNewApp: false), under: rebrab)
        place(Self.placement("com.t:T"), under: thaw)
        #expect(enqueued == ["com.n:N"] && slotted == ["com.t:T"], "a later icon is only assigned; Thaw's path takes the slot")
        // The live environment's closures, on an app state whose controller isn't this one: each stops the placement.
        let environment = try #require(live)
        #expect(environment.blocker() == "Rebrab's section controller has changed")
        #expect(!environment.layoutApplying() && !environment.swapBusy())
        #expect(!environment.isListed("com.n:N"), "the item cache doesn't list it")
        #expect(environment.markerIndex(.hidden, ["com.a:A"]) == nil && environment.markerBeside(.visible) == nil, "the default marker")
        #expect(environment.name("com.n:N") == "com.n:N")
        #expect(await environment.hasKey("com.n:N") == false, "no key in a table the test can't read")
        let bar = ArrivalPlacement.VisibleBar.live(appState: appState, controller: rebrab, since: .now)
        #expect(bar.refusal() == "Rebrab's section controller has changed")
        #expect(!bar.stopped(), "no swap and no layout apply")
        #expect(ExplicitLayoutEdit.perform { bar.store().base is MechanismPositionStore }, "inside the edit, the live store")
        // No Visible control item in a test app state: the nudge isn't armed, and the move's activity is noted.
        if appState.menuBarManager.controlItem(withName: .visible) == nil {
            #expect(!bar.didWrite() && appState.itemManager.moveActivity.occurred(within: .seconds(2)))
        }
        let icon = Self.item("com.n", "N")
        #expect(bar.display() == nil, "no walk yet")
        #expect(bar.inVisible(icon) == (rebrab.section(for: icon) == .visible), "the controller's sections")
    }

    private static func item(_ namespace: String, _ title: String) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string(namespace), title: title, instanceIndex: 0), windowID: 1, ownerPID: 1, sourcePID: 1,
            bounds: CGRect(x: 100, y: 0, width: 24, height: 24), title: title, isOnScreen: true
        )
    }

    // MARK: Which marker

    @Test("Only a marker the user set places: the default one, Reset Settings', a gone anchor and another section's don't")
    func onlyAMarkerTheUserSet() {
        let others = ["com.a:A", "com.b:B"]
        func index(_ marker: NewItemsPlacement, markerSection: MenuBarSectionName? = .hidden, effective: MenuBarSectionName = .hidden) -> Int? {
            ArrivalPlacement.userSetMarkerIndex(marker, markerSection: markerSection, newItemsSection: effective, in: .hidden, among: others)
        }
        #expect(index(.defaultValue) == nil, "the out-of-the-box marker")
        let appState = AppState()
        appState.itemManager.updateNewItemsPlacement(section: .hidden, arrangedViews: [])
        #expect(index(appState.itemManager.newItemsPlacement) == nil, "what Reset Settings leaves")
        #expect(index(NewItemsPlacement(sectionKey: "hidden", anchorIdentifier: "com.gone:G", relation: .rightOfAnchor)) == nil, "a gone anchor")
        #expect(index(NewItemsPlacement(sectionKey: "hidden", anchorIdentifier: "com.a:A", relation: .sectionDefault)) == nil)
        let right = NewItemsPlacement(sectionKey: "hidden", anchorIdentifier: "com.a:A", relation: .rightOfAnchor)
        #expect(index(right) == 1)
        #expect(index(NewItemsPlacement(sectionKey: "hidden", anchorIdentifier: "com.b:B", relation: .leftOfAnchor)) == 1)
        #expect(index(right, markerSection: .visible) == nil, "the marker is in another section")
        #expect(index(right, effective: .alwaysHidden) == nil, "new items go to another section")
    }

    @Test("The one move's anchor and side: only for a marker the user set in the section, as the index counts it")
    func markerAnchor() {
        let right = NewItemsPlacement(sectionKey: "visible", anchorIdentifier: "com.a:A", relation: .rightOfAnchor)
        let anchor = { (marker: NewItemsPlacement, markerSection: MenuBarSectionName?, effective: MenuBarSectionName) in
            ArrivalPlacement.userSetMarkerAnchor(marker, markerSection: markerSection, newItemsSection: effective, in: .visible)
        }
        #expect(anchor(right, .visible, .visible) == ArrivalPlacement.Beside(anchor: "com.a:A", rightOfAnchor: true))
        let left = NewItemsPlacement(sectionKey: "visible", anchorIdentifier: "com.a:A", relation: .leftOfAnchor)
        #expect(anchor(left, .visible, .visible) == ArrivalPlacement.Beside(anchor: "com.a:A", rightOfAnchor: false))
        #expect(anchor(.defaultValue, .visible, .visible) == nil, "the out-of-the-box marker")
        #expect(anchor(NewItemsPlacement(sectionKey: "visible", anchorIdentifier: "com.a:A", relation: .sectionDefault), .visible, .visible) == nil)
        #expect(anchor(right, .hidden, .visible) == nil && anchor(right, .visible, .hidden) == nil, "another section")
    }

    @Test("The bar confirms the move only when the icon is its anchor's next drawn item on the marker's side")
    func besideOnTheBar() {
        func item(_ name: String, x: Double) -> MenuBarItem {
            MenuBarItem(
                tag: MenuBarItemTag(namespace: .string("com.\(name)"), title: name, instanceIndex: 0), windowID: CGWindowID(x + 2000), ownerPID: 1,
                sourcePID: 1, bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: name, isOnScreen: true
            )
        }
        let right = ArrivalPlacement.Beside(anchor: "com.A:A", rightOfAnchor: true), left = ArrivalPlacement.Beside(anchor: "com.A:A", rightOfAnchor: false)
        let placed = [item("B", x: 200), item("N", x: 130), item("A", x: 100)]
        #expect(ArrivalPlacement.isBeside("com.N:N", right, among: placed) && !ArrivalPlacement.isBeside("com.N:N", left, among: placed))
        let leftOf = [item("N", x: 50), item("A", x: 100), item("B", x: 130)]
        #expect(!ArrivalPlacement.isBeside("com.N:N", right, among: leftOf) && ArrivalPlacement.isBeside("com.N:N", left, among: leftOf))
        let apart = [item("A", x: 100), item("B", x: 130), item("N", x: 160)]
        #expect(!ArrivalPlacement.isBeside("com.N:N", right, among: apart), "another item between them")
        #expect(!ArrivalPlacement.isBeside("com.N:N", right, among: [item("N", x: 130)]), "no anchor drawn")
        // A second display, left of the main one, draws its own copies: only the item cache's display counts.
        let twoDisplays = [item("A", x: -900), item("B", x: -870), item("N", x: -800), item("A", x: 100), item("N", x: 130)]
        let main = CGRect(x: 0, y: 0, width: 1512, height: 982)
        #expect(!ArrivalPlacement.isBeside("com.N:N", right, among: twoDisplays), "sorted across displays, the other display's copies come first")
        #expect(ArrivalPlacement.isBeside("com.N:N", right, among: ArrivalPlacement.onDisplay(twoDisplays, main)))
        #expect(ArrivalPlacement.onDisplay(twoDisplays, nil).count == 5, "no display read: every item")
    }

    @Test("In Visible, a marker beside an item the record doesn't list commits nothing and still moves the icon on the bar")
    func visibleAnchorNotInTheRecord() async throws {
        let fixture = ListingFixture(prefix: "ArrivalPlacementTests")
        let controller = try fixture.controller(saved: ["visible": ["com.b:B", "com.n:N"]])
        let marker = NewItemsPlacement(sectionKey: "visible", anchorIdentifier: "com.clock:Clock", relation: .rightOfAnchor)
        let committed = ExplicitLayoutEdit.perform {
            controller.commitArrival("com.n:N", in: .visible) {
                ArrivalPlacement.userSetMarkerIndex(marker, markerSection: .visible, newItemsSection: .visible, in: .visible, among: $0)
            }
        }
        #expect(committed == nil)
        #expect(controller.sectionItemOrder[.visible] == ["com.b:B", "com.n:N"], "the record is as it was")
        let log = Log()
        var environment = Self.environment(log)
        environment.markerIndex = { _, _ in nil }
        await ArrivalPlacement.place(Self.placement(in: .visible), in: environment)
        #expect(log.events == ["commit com.n:N", "write com.n:N"] && log.uncommitted.isEmpty, "no commit, and the move on the bar (lead, round 2)")
        // In a concealed section, or in Visible with no marker the user set, it stays an assignment.
        for (section, beside) in [(MenuBarSectionName.hidden, ArrivalPlacement.Beside(anchor: "com.clock:Clock", rightOfAnchor: true)), (.visible, nil)] {
            let none = Log()
            var unset = Self.environment(none)
            unset.markerIndex = { _, _ in nil }
            unset.markerBeside = { _ in beside }
            await ArrivalPlacement.place(Self.placement(in: section), in: unset)
            #expect(none.events == ["commit com.n:N"], "\(section): asked, found no marker, wrote nothing")
        }
    }

    @Test("The controller commits the place inside the explicit edit, and takes it back only while the record is what it committed")
    func controllerCommitAndUncommit() throws {
        let fixture = ListingFixture(prefix: "ArrivalPlacementTests")
        let controller = try fixture.controller(saved: ["hidden": ["com.a:A", "com.b:B", "com.n:N"]])
        let right = { (others: [String]) in others.firstIndex(of: "com.a:A").map { $0 + 1 } }
        let committed = try #require(ExplicitLayoutEdit.perform { controller.commitArrival("com.n:N", in: .hidden, markerIndex: right) })
        #expect(committed == ArrivalPlacement.Commit(
            section: .hidden, before: ["com.a:A", "com.b:B", "com.n:N"], after: ["com.a:A", "com.n:N", "com.b:B"], identifier: "com.n:N"
        ))
        #expect(controller.sectionItemOrder[.hidden] == committed.after)
        controller.uncommitArrival(committed)
        #expect(controller.sectionItemOrder[.hidden] == committed.before, "the bar didn't take it: Layout lists it where it was")
        _ = ExplicitLayoutEdit.perform { controller.commitArrival("com.n:N", in: .hidden, markerIndex: right) }
        controller.setSectionOrder(["com.b:B", "com.n:N", "com.a:A"], for: .hidden)
        controller.uncommitArrival(committed)
        #expect(controller.sectionItemOrder[.hidden] == ["com.b:B", "com.n:N", "com.a:A"], "an order made since stands")
        let already = try #require(ExplicitLayoutEdit.perform { controller.commitArrival("com.n:N", in: .hidden) { _ in 1 } })
        #expect(already.before == already.after, "at the marker already: nothing changes, and the write still runs")
    }

    // MARK: When

    @Test("Stood down, Manual or with the move breaker open: no commit and no write")
    func blockersStopIt() async {
        for reason in [
            ArrivalPlacement.blocker(standDownReason: "test", arrangementIsManual: false, breakerIsOpen: false),
            ArrivalPlacement.blocker(standDownReason: nil, arrangementIsManual: true, breakerIsOpen: false),
            ArrivalPlacement.blocker(standDownReason: nil, arrangementIsManual: false, breakerIsOpen: true),
        ] {
            #expect(reason != nil)
            let log = Log()
            await ArrivalPlacement.place(Self.placement(), in: Self.environment(log, blocker: { reason }))
            #expect(log.events.isEmpty, "\(reason ?? ""): nothing")
        }
        #expect(ArrivalPlacement.blocker(standDownReason: nil, arrangementIsManual: false, breakerIsOpen: false) == nil)
    }

    @Test("Manual, a stand-down, a ⌘-drag or a Layout edit after the commit: no write, and a concealed place comes out again")
    func nothingWrittenOnceTheUserOrdered() async {
        for section in [MenuBarSectionName.hidden, .visible] {
            let blocked = Log()
            await ArrivalPlacement.place(Self.placement(in: section), in: Self.environment(blocked, blocker: {
                blocked.looks += 1
                return blocked.looks > 1 ? "Manual" : nil
            }))
            #expect(blocked.events == ["commit com.n:N"], "\(section): committed, then Manual, so no write")
            let ordered = Log()
            await ArrivalPlacement.place(Self.placement(in: section), in: Self.environment(ordered, userOrdered: { _ in true }))
            #expect(ordered.events == ["commit com.n:N"] && ordered.posted.isEmpty, "\(section): the user's order stands, unannounced")
            #expect(ordered.uncommitted.count == (section == .visible ? 0 : 1) && blocked.uncommitted.count == ordered.uncommitted.count)
        }
    }

    @Test("A profile apply, a restore or a reset holds the placement until it ends; one that outlasts the wait leaves an assignment")
    func waitsForALayoutApply() async {
        let log = Log()
        await ArrivalPlacement.place(Self.placement(), in: Self.environment(log, layoutApplying: {
            log.looks += 1
            return log.looks < 3
        }))
        #expect(log.events == ["commit com.n:N", "write com.n:N"])
        let stuck = Log()
        await ArrivalPlacement.place(Self.placement(), in: Self.environment(stuck, layoutApplying: { true }))
        #expect(stuck.events.isEmpty)
    }

    @Test("A swap landing or swapping back holds the placement until it ends; one that outlasts the wait leaves an assignment")
    func waitsForASwap() async {
        // Its own pending count, apart from every other suite's (#152 round 3, item 11).
        await ArrivalPending.$pendingCount.withValue(.init()) {
            let log = Log()
            var environment = Self.environment(log)
            environment.swapBusy = {
                log.looks += 1
                return log.looks < 3
            }
            await ArrivalPlacement.place(Self.placement(), in: environment)
            #expect(log.events == ["commit com.n:N", "write com.n:N"] && log.looks == 4)
            let stuck = Log()
            var busy = Self.environment(stuck)
            busy.swapBusy = { true }
            await ArrivalPlacement.place(Self.placement(), in: busy)
            #expect(stuck.events.isEmpty && ArrivalPlacement.pending == 0)
        }
    }

    @Test("An app that quit while the placement waited: no commit and no write")
    func quitAppIsNotPlaced() async {
        let log = Log()
        var environment = Self.environment(log)
        environment.isListed = { _ in false }
        await ArrivalPlacement.place(Self.placement(in: .visible), in: environment)
        #expect(log.events.isEmpty && log.posted.isEmpty)
    }

    @Test("A Hidden arrival with no key yet is an assignment: no commit, no write, nothing said; Visible still waits on the bar")
    func concealedWithoutAKey() async {
        // Its own pending count, apart from every other suite's (#152 round 3, item 11).
        await ArrivalPending.$pendingCount.withValue(.init()) {
            for section in [MenuBarSectionName.hidden, .alwaysHidden, .visible] {
                let log = Log()
                var environment = Self.environment(log)
                environment.hasKey = { _ in false }
                environment.layoutApplying = {
                    log.looks += 1
                    return false
                }
                await ArrivalPlacement.place(Self.placement(in: section), in: environment)
                if section == .visible {
                    #expect(log.events == ["commit com.n:N", "write com.n:N"], "Visible's move waits for the key itself")
                } else {
                    #expect(log.events.isEmpty && log.posted.isEmpty && log.uncommitted.isEmpty && log.looks == 0, "\(section): not even the wait")
                }
            }
            #expect(ArrivalPlacement.pending == 0)
        }
    }

    @Test("Placements run one at a time: the next commits only once the one before has landed, so neither yields to the other")
    func placementsRunInTurn() async {
        // Its own pending count, apart from every other suite's (#152 round 3, item 11).
        await ArrivalPending.$pendingCount.withValue(.init()) {
            let log = Log()
            let gate = AsyncGate()
            let environment = Self.environment(log, landing: { icon in
                if icon == "com.a2:A2" { await gate.wait() }
                return SwapLanding(confirmed: true, placed: [icon])
            })
            let first = ArrivalPlacement.enqueue(Self.placement("com.a2:A2", in: .visible), in: environment)
            let second = ArrivalPlacement.enqueue(Self.placement("com.b2:B2", in: .visible), in: environment)
            for _ in 0 ..< 20 { await Task.yield() }
            #expect(log.events == ["commit com.a2:A2", "write com.a2:A2"], "the second waits for the first's landing")
            #expect(ArrivalPlacement.pending == 1, "a swap waits for the one in flight")
            gate.open()
            _ = await first.value
            _ = await second.value
            #expect(log.events == ["commit com.a2:A2", "write com.a2:A2", "commit com.b2:B2", "write com.b2:B2"])
            #expect(ArrivalPlacement.pending == 0)
        }
    }

    @Test("A placement's commit is the user's for a swap in flight, but never a Layout edit a landing yields to")
    func commitNeverMakesALandingYield() {
        let started = ContinuousClock.now
        let lastLayoutEdit = SwapController.lastLayoutEdit
        let log = Log()
        let committed = ArrivalPlacement.commit("com.n:N", in: .hidden, environment: Self.environment(log))
        #expect(committed != nil)
        #expect(log.scopes.first?.explicit == true && log.scopes.first?.moved == ["com.n:N"], "explicit, with the icon its only moved item")
        #expect(SwapController.lastLayoutEdit == lastLayoutEdit)
        #expect(!MenuBarItemManager.userOrderedVisible(
            explicitApplyPending: false, dragging: false, lastDragEnd: nil, lastLayoutEdit: SwapController.lastLayoutEdit, since: started
        ), "a landing that began before it doesn't yield")
    }

    // MARK: What it says

    @Test("A concealed write runs under the one-key allowlist naming the icon; placed only when the store wrote its key")
    func concealedWriteIsScoped() async {
        let log = Log()
        await ArrivalPlacement.place(Self.placement(), in: Self.environment(log))
        let scope = log.scopes.last
        #expect(scope?.explicit == true && scope?.moved == ["com.n:N"] && scope?.active == true && scope?.arriving == ["com.n:N"])
        #expect(log.uncommitted.isEmpty && log.posted.isEmpty, "placed")
        let unwritten = Log()
        await ArrivalPlacement.place(Self.placement(), in: Self.environment(unwritten, landing: { _ in SwapLanding(confirmed: true) }))
        #expect(unwritten.uncommitted.count == 1 && unwritten.posted.isEmpty, "a write that wrote nothing isn't placed, nor refused")
    }

    @Test("The outcome: a refusal says why; a yield, a missed confirmation or no key written is not confirmed; else placed")
    func outcomes() {
        let icon = "com.n:N"
        #expect(ArrivalPlacement.outcome(of: SwapLanding(confirmed: false, refused: [icon: "why"]), for: icon) == .refused("why"))
        #expect(ArrivalPlacement.outcome(of: SwapLanding(confirmed: true, placed: [icon], yielded: true), for: icon) == .notConfirmed)
        #expect(ArrivalPlacement.outcome(of: SwapLanding(confirmed: true), for: icon) == .notConfirmed, "the store wrote nothing")
        #expect(ArrivalPlacement.outcome(of: SwapLanding(confirmed: false, placed: [icon]), for: icon) == .notConfirmed)
        #expect(ArrivalPlacement.outcome(of: SwapLanding(confirmed: true, placed: [icon]), for: icon) == .placed)
    }

    @Test("A refusal is told once, quietly, naming the item and why; a place the bar refused comes out of a concealed record")
    func refusalIsToldOnce() async {
        for section in [MenuBarSectionName.hidden, .visible] {
            let log = Log()
            await ArrivalPlacement.place(Self.placement(in: section), in: Self.environment(log, landing: {
                SwapLanding(confirmed: false, refused: [$0: "placing it would have moved other items"])
            }))
            #expect(log.posted.count == 1 && log.posted.first?.announcesUrgently == false, "\(section)")
            #expect(log.posted.first?.message.contains("placing it would have moved other items") == true)
            #expect(log.posted.first?.screenTarget?.itemIdentifiers == ["com.n:N"], "screened at render once it's locked (2.7)")
            #expect(log.uncommitted.count == (section == .visible ? 0 : 1))
            let told = Log()
            await ArrivalPlacement.place(Self.placement(in: section), in: Self.environment(told, landing: {
                SwapLanding(confirmed: false, refused: [$0: "the menu bar is hidden"], posted: true)
            }))
            #expect(told.posted.isEmpty, "\(section): the store told Layout already")
        }
    }

    @Test("Each reason reads in the refusal: the writer's, the hidden bar's, an unnamed item's and every skip's")
    func refusalReasons() {
        let reasons = [
            "placing it would have moved other items", "placing it would have passed another item",
            "an item Rebrab can’t place stands next to it", "its app renumbered its items", "the order couldn’t be written",
            "the menu bar is hidden", "its app’s items can’t be told apart", "the order can’t be written now", "the section is shown",
            "the screen is locked", "its section has nothing else to order it against", "macOS hasn’t given it a place in the order yet",
            "macOS hasn’t drawn it on the menu bar yet", "macOS put it in the menu bar’s overflow, so there’s no room to place it",
            "the item the New Items marker is next to isn’t on the menu bar",
            "the item the New Items marker is next to has no certain place in the order",
            "the item the New Items marker is next to is in the menu bar’s overflow, so there’s no room to place it",
            "Rebrab can’t read the menu bar now", "the menu bar’s reads disagree about where it is",
        ]
        for reason in reasons {
            let refusal = ArrivalPlacement.refusal(itemName: "Fixture", reason: reason)
            #expect(refusal.title.contains("“Fixture”") && refusal.title.contains("New Items marker"))
            #expect(refusal.message == "Rebrab left it where macOS put it, in its section: \(reason).")
            #expect(!refusal.announcesUrgently)
        }
    }

    @Test("A place the bar didn't take comes back out while the icon follows what it followed then, whatever else arrived since")
    func takingBack() {
        let placed = ArrivalPlacement.Commit(section: .hidden, before: ["a", "b", "n"], after: ["a", "n", "b"], identifier: "n")
        #expect(ArrivalPlacement.takingBack(placed, from: ["a", "n", "b"]) == ["a", "b", "n"])
        #expect(ArrivalPlacement.takingBack(placed, from: ["a", "n", "b", "m"]) == ["a", "b", "n", "m"], "a second arrival since")
        #expect(ArrivalPlacement.takingBack(placed, from: ["m", "a", "n", "b"]) == ["m", "a", "b", "n"])
        #expect(ArrivalPlacement.takingBack(placed, from: ["a", "n", "m"]) == ["a", "m", "n"], "what it followed before has gone")
        #expect(ArrivalPlacement.takingBack(placed, from: ["b", "n", "a"]) == nil, "the user moved it since")
        #expect(ArrivalPlacement.takingBack(placed, from: ["a", "b"]) == nil, "it's gone")
        let first = ArrivalPlacement.Commit(section: .hidden, before: ["n", "a", "b"], after: ["a", "n", "b"], identifier: "n")
        #expect(ArrivalPlacement.takingBack(first, from: ["a", "n", "b", "m"]) == ["n", "a", "b", "m"])
        let unchanged = ArrivalPlacement.Commit(section: .hidden, before: ["a", "n"], after: ["a", "n"], identifier: "n")
        #expect(ArrivalPlacement.takingBack(unchanged, from: ["a", "n"]) == nil)
    }

    @Test("Visible's gate: each of its conditions alone stops the move, with why; none of them lets it go")
    func visibleGate() {
        func gate(
            blocker: String? = nil, revealed: MenuBarSectionName? = nil, roomMade: Bool = false, restarting: Bool = false,
            drawn: Bool = true, ignores: Bool = false, nudgeHeld: Bool = false, locked: Bool = false
        ) -> String? {
            ArrivalPlacement.visibleGate(
                blocker: blocker, revealed: revealed, roomMade: roomMade, agentRestarting: restarting, barDrawn: drawn,
                agentIgnoresPositions: ignores, nudgeHeld: nudgeHeld, screenLocked: locked
            )
        }
        #expect(gate() == nil)
        #expect(gate(blocker: "Manual") == "Manual")
        #expect(gate(revealed: .hidden) != nil && gate(revealed: .alwaysHidden) != nil)
        #expect(gate(roomMade: true) != nil && gate(restarting: true) != nil && gate(drawn: false) != nil)
        #expect(gate(ignores: true) != nil && gate(locked: true) != nil)
        #expect(gate(nudgeHeld: true) == "the menu bar is still settling after a reveal or a hide", "the nudge's settling hold")
    }

    @Test("A skip notes its reason only where the writer hasn't said why")
    func skipsDontOverwriteTheWriter() {
        let report = SwapLandingReport()
        SwapLandingReport.$current.withValue(report) {
            SwapLandingReport.noteRefused("placing it would have moved other items", items: ["com.n:N"])
            SwapLandingReport.noteSkipped("the order couldn’t be written", items: ["com.n:N", "com.m:M"])
        }
        #expect(report.refused == ["com.n:N": "placing it would have moved other items", "com.m:M": "the order couldn’t be written"])
    }

    // MARK: MB-SEC-042's answer

    @Test("An answer that put the icon in another section while its placement waited stops it, before the commit and before the write")
    func answerWinsOverAPlacementInFlight() async {
        let before = Log()
        var reassigned = Self.environment(before)
        reassigned.assignedSection = { _ in .visible }
        await ArrivalPlacement.place(Self.placement(in: .hidden), in: reassigned)
        #expect(before.events.isEmpty, "no commit, no write")
        let during = Log()
        var midFlight = Self.environment(during)
        midFlight.assignedSection = { _ in
            during.looks += 1
            return during.looks == 1 ? .hidden : .visible
        }
        await ArrivalPlacement.place(Self.placement(in: .hidden), in: midFlight)
        #expect(during.events == ["commit com.n:N"], "reassigned after the commit: no write")
        #expect(during.uncommitted.count == 1, "and the concealed record takes it back")
        let same = Log()
        var unchanged = Self.environment(same)
        unchanged.assignedSection = { _ in .hidden }
        await ArrivalPlacement.place(Self.placement(in: .hidden), in: unchanged)
        #expect(same.events == ["commit com.n:N", "write com.n:N"], "still in its section: placed")
    }

    private static let askedAt = Date(timeIntervalSince1970: 1_800_000_000)

    private static func answer(
        _ base: ArrivalPlacement.Environment,
        in section: MenuBarSectionName = .visible,
        answeredAt: ContinuousClock.Instant = .now,
        allowsMove: @escaping @MainActor () -> Bool = { true },
        movedSince: (@MainActor (String, Date) -> Bool)? = nil
    ) -> ArrivalPlacement.Environment {
        let context = ArrivalTriage.AnswerContext(askedAt: askedAt, answeredAt: answeredAt)
        let others: @MainActor (MenuBarSectionName) -> [String] = { _ in ["com.a:A", "com.b:B"] }
        guard let movedSince else {
            return ArrivalTriage.answerEnvironment(
                base, identifier: "com.n:N", section: section, context: context, others: others, drawnVisible: { [] }, allowsMove: allowsMove
            )
        }
        return ArrivalTriage.answerEnvironment(
            base,
            identifier: "com.n:N",
            section: section,
            context: context,
            others: others,
            drawnVisible: { [] },
            allowsMove: allowsMove,
            movedSince: movedSince
        )
    }

    @Test("An answer's placement counts the user's moves from the answer at the latest, not from when it got its turn")
    func answerCountsFromTheAnswer() async {
        let answeredAt = ContinuousClock.now - .seconds(60)
        let log = Log()
        var base = Self.environment(log, userOrdered: {
            log.instants.append($0)
            return false
        })
        base.writeVisible = { icon, _, started in
            log.instants.append(started)
            log.events.append("write \(icon)")
            return SwapLanding(confirmed: true, placed: [icon])
        }
        await ArrivalPlacement.place(Self.placement(in: .visible), in: Self.answer(base, answeredAt: answeredAt))
        #expect(log.events == ["commit com.n:N", "write com.n:N"])
        #expect(log.instants.count >= 2 && log.instants.allSatisfy { $0 == answeredAt }, "the check and the write")
    }

    @Test("A move since the question was asked, read from the real log, or a lock on its section: no commit and no write")
    func answerYields() async {
        UserMoveLog.reset()
        defer { UserMoveLog.reset() }
        let moved = Log()
        UserMoveLog.note(["com.n:N"], at: Self.askedAt + 1)
        await ArrivalPlacement.place(Self.placement(in: .visible), in: Self.answer(Self.environment(moved)))
        #expect(moved.events.isEmpty, "the user moved it since it was asked")
        UserMoveLog.reset()
        let earlier = Log()
        UserMoveLog.note(["com.n:N"], at: Self.askedAt - 1)
        await ArrivalPlacement.place(Self.placement(in: .visible), in: Self.answer(Self.environment(earlier)))
        #expect(earlier.events == ["commit com.n:N", "write com.n:N"], "a move before it was asked doesn't count")
        let locked = Log()
        await ArrivalPlacement.place(Self.placement(in: .hidden), in: Self.answer(Self.environment(locked), in: .hidden, allowsMove: { false }))
        #expect(locked.events.isEmpty, "a lock on its section")
        let midFlight = Log()
        var lockedLater = Self.environment(midFlight)
        lockedLater.markerBeside = { _ in ArrivalPlacement.Beside(anchor: "com.a:A", rightOfAnchor: true) }
        await ArrivalPlacement.place(Self.placement(in: .visible), in: Self.answer(lockedLater, allowsMove: {
            midFlight.looks += 1
            return midFlight.looks == 1
        }))
        #expect(midFlight.events == ["commit com.n:N"], "locked again after the commit: the bar isn't written")
    }

    @Test("A refused answer names its section, and names the New Items marker only when the marker was used")
    func answerRefusalWording() async {
        for usesMarker in [false, true] {
            let log = Log()
            var base = Self.environment(log, landing: { SwapLanding(confirmed: false, refused: [$0: "placing it would have moved other items"]) })
            if !usesMarker { base.markerIndex = { _, _ in nil } }
            await ArrivalPlacement.place(Self.placement(in: .hidden), in: Self.answer(base, in: .hidden, movedSince: { _, _ in false }))
            let refusal = log.posted.first
            #expect(log.posted.count == 1 && refusal?.message.contains("placing it would have moved other items") == true)
            #expect(refusal?.screenTarget?.itemIdentifiers == ["com.n:N"], "it keeps what it names (MB-SEC-056)")
            if usesMarker {
                #expect(refusal?.title.contains("New Items marker") == true)
            } else {
                #expect(refusal?.title == "Couldn’t place “Fixture” in \(MenuBarSectionName.hidden.localizedName)")
            }
        }
    }
}

/// Holds a fake landing until the test opens it.
@MainActor
final class AsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    var isWaiting: Bool { !waiters.isEmpty }

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}
