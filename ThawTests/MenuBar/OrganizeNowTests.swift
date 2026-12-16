//
//  OrganizeNowTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-038: Organize names only what's out of place, writes exactly those keys as one explicit edit, leaves an
/// overflowed item it doesn't name where it is, and its undo puts the table back and checks that it did. Everything but
/// the bar's live reads runs through OrganizeRun, the code the app runs: its gates, plans, write paths, write scope, the
/// writer's ledger, its undo and its undo step, with the real store against a fake order table. A drawn section is written
/// by the store's order write with the section's order as the app's apply takes it (orderToApply), and a concealed one by
/// the app's own concealed write (writeConcealedOrder).
@MainActor
@Suite("Organize (MB-SEC-038)", .serialized, .scratchDefaults)
struct OrganizeNowTests {
    static let open = OrganizeRun.Gates(underRebrab: true, canWriteTable: true, stoodDown: false, screenLocked: false, barHidden: false)

    // MARK: The rules

    @Test("The fewest items that restore the recorded order are named, and nothing when it's already in order")
    func outOfPlace() {
        #expect(OrganizeNow.outOfPlace(recorded: ["a:A", "b:B", "c:C", "d:D"], current: ["a:A", "b:B", "c:C", "d:D"]).isEmpty)
        let one = OrganizeNow.outOfPlace(recorded: ["a:A", "b:B", "c:C", "d:D"], current: ["a:A", "c:C", "b:B", "d:D"])
        #expect(one.count == 1, "one swap needs one item moved; named \(one)")
        #expect(OrganizeNow.outOfPlace(recorded: ["a:A", "b:B", "c:C"], current: ["c:C", "a:A", "b:B"]) == ["c:C"])
    }

    @Test("An item only the record lists isn't named; the table order leaves out an unkeyed member and breaks ties by name")
    func unlistedItemsStay() {
        #expect(OrganizeNow.outOfPlace(recorded: ["o:O", "a:A", "b:B"], current: ["a:A", "b:B"]).isEmpty)
        let order = OrganizeNow.tableOrder(of: ["a:A", "b:B", "c:C"], keyOf: { $0 == "c:C" ? nil : "k-\($0)" }, values: ["k-a:A": 100, "k-b:B": 300])
        #expect(order == ["b:B", "a:A"])
        #expect(OrganizeNow.tableOrder(of: ["b", "a"], keyOf: { $0 }, values: ["a": 5, "b": 5]) == ["a", "b"])
    }

    @Test("The target anchors only on drawn, in-place items with a table place, and never puts an item at the end (Opus 3)")
    func targetAnchors() {
        // Record A, O, C, W; the table has O (folded) far left, then A, W, C. C is out of place.
        let folded = OrganizeNow.target(recorded: ["a", "o", "c", "w"], current: ["o", "a", "w", "c"], outOfPlace: ["c"], anchors: ["a", "w", "c"])
        #expect(folded.order == ["o", "a", "c", "w"], "C goes after A, not after the folded O")
        // Record K1, U1, X, U2, K2; U1 and U2 are drawn without a key, X is drawn far left: X goes between K1 and K2.
        let unkeyed = OrganizeNow.target(recorded: ["k1", "u1", "x", "u2", "k2"], current: ["x", "k1", "k2"], outOfPlace: ["x"], anchors: ["k1", "u1", "x", "u2", "k2"])
        #expect(unkeyed.order == ["k1", "x", "k2"])
        #expect(unkeyed.unanchored.isEmpty)
        // No keyed anchor on either side: X stays at its table place, and is reported unanchored.
        let alone = OrganizeNow.target(recorded: ["u1", "x", "u2"], current: ["k9", "x"], outOfPlace: ["x"], anchors: ["u1", "u2"])
        #expect(alone.order == ["k9", "x"])
        #expect(alone.unanchored == ["x"])
    }

    @Test("Undo: exact while each key holds Organize's value or its earlier one, by order after a renumbering, refused once one moved")
    func undoPlan() {
        let written = OrganizeNow.Written(
            firstFrom: ["c": 550, "n": nil], beforeTable: ["a": 600, "c": 550, "w": 500], afterTable: ["a": 600, "w": 500, "c": 475, "n": 300]
        )
        #expect(written.changed == ["c", "n"])
        #expect(written.added == ["n"])
        #expect(OrganizeNow.undoPlan(written, current: ["a": 600, "w": 500, "c": 475, "n": 300]) == .exact)
        #expect(OrganizeNow.undoPlan(written, current: ["a": 600, "w": 500, "c": 550, "n": 300]) == .exact, "a retry after a partial undo")
        guard case let .byOrder(values) = OrganizeNow.undoPlan(written, current: ["a": 610, "w": 505, "c": 480, "n": 301]) else {
            Issue.record("expected an undo by order")
            return
        }
        #expect(values.keys.sorted() == ["c"])
        #expect((values["c"] ?? 0) < 610 && (values["c"] ?? 0) > 505)
        #expect(OrganizeNow.undoPlan(written, current: ["a": 600, "w": 500, "c": 700, "n": 300]) == .refused(OrganizeNow.movedSince))
        // A ledger with no read of what Organize left can't tell a later move from a renumbering (Opus r3 F1).
        let blind = OrganizeNow.Written(firstFrom: ["c": 550], beforeTable: ["a": 600, "c": 550], afterTable: [:])
        #expect(OrganizeNow.undoPlan(blind, current: ["a": 600, "c": 900]) == .refused(OrganizeNow.movedSince))
    }

    @Test("Undo by order with several keys at both ends, and a key added since, puts back the earlier order")
    func undoByOrderAtTheEnds() {
        // Before: A, B, C, D. Organize moved D to the front and A to between C and D.
        let written = OrganizeNow.Written(
            firstFrom: ["a": 600, "d": 300], beforeTable: ["a": 600, "b": 500, "c": 400, "d": 300], afterTable: ["d": 650, "b": 500, "c": 400, "a": 350]
        )
        // MenuBarAgent renumbered, keeping D, B, C, A; and E arrived between B and C.
        var current: [String: Double] = ["d": 651, "b": 501, "c": 401, "a": 351, "e": 450]
        guard case let .byOrder(values) = OrganizeNow.undoPlan(written, current: current) else {
            Issue.record("expected an undo by order")
            return
        }
        current.merge(values) { $1 }
        #expect(OrganizeNow.ranked(current) == ["a", "b", "e", "c", "d"], "A first and D last again; E keeps its place")
    }

    @Test("The write path: Visible and a revealed section through the order apply with the target, a concealed one through the concealed write")
    func writePaths() {
        let target = ["t1", "t2"]
        #expect(OrganizeRun.WritePath.path(for: .visible, target: target, revealed: nil) == .drawn(orderOverride: [.visible: target], whileRevealing: nil))
        #expect(OrganizeRun.WritePath.path(for: .hidden, target: target, revealed: .hidden) == .drawn(orderOverride: [.hidden: target], whileRevealing: .hidden))
        #expect(OrganizeRun.WritePath.path(for: .hidden, target: target, revealed: .alwaysHidden) == .drawn(orderOverride: [.hidden: target], whileRevealing: .alwaysHidden))
        #expect(OrganizeRun.WritePath.path(for: .hidden, target: target, revealed: nil) == .concealed(order: target))
        #expect(OrganizeRun.WritePath.path(for: .alwaysHidden, target: target, revealed: .hidden) == .concealed(order: target))
    }

    @Test("The routing calls the app's writers with the path's arguments: the override, the section revealed and a user's reorder")
    func writersRouting() async throws {
        final class Calls {
            var drawn: [(MenuBarSectionName, [MenuBarSectionName: [String]], MenuBarSectionName?, LayoutChangeReason)] = []
            var concealed: [(MenuBarSectionName, [String])] = []
        }
        let calls = Calls()
        let writers = OrganizeRun.Writers(
            drawn: { section, orderOverride, whileRevealing, reason, _ in calls.drawn.append((section, orderOverride, whileRevealing, reason)) },
            concealed: { section, order in calls.concealed.append((section, order)) }
        )
        let lane = RepairLane()
        let hold = try #require(await lane.enter(.authoredOrderApply, priority: .user))
        defer { lane.leave(hold) }
        await OrganizeRun.write(.hidden, .drawn(orderOverride: [.hidden: ["h2", "h1"]], whileRevealing: .alwaysHidden), permit: StoreWritePermit(hold), writers: writers)
        await OrganizeRun.write(.alwaysHidden, .concealed(order: ["a2", "a1"]), permit: StoreWritePermit(hold), writers: writers)
        #expect(calls.drawn.count == 1)
        #expect(calls.drawn.first?.0 == .hidden)
        #expect(calls.drawn.first?.1 == [.hidden: ["h2", "h1"]])
        #expect(calls.drawn.first?.2 == .alwaysHidden)
        #expect(calls.drawn.first?.3 == .userReorder, "a user's reorder, which Manual lets through")
        #expect(calls.concealed.count == 1)
        #expect(calls.concealed.first?.0 == .alwaysHidden)
        #expect(calls.concealed.first?.1 == ["a2", "a1"], "the concealed write takes the target")
    }

    @Test("A section apply's order is the override (or the record) kept to the items in that section")
    func sectionOrder() {
        let sections: [String: MenuBarSection.Name] = ["h1": .hidden, "h2": .hidden, "v": .visible]
        let order = MenuBarItemManager.sectionOrder(.hidden, override: [.hidden: ["h2", "v", "h1"]], recorded: [:]) { sections[$0] }
        #expect(order == ["h2", "h1"])
        #expect(MenuBarItemManager.sectionOrder(.visible, override: [:], recorded: [.visible: ["v", "h1"]]) { sections[$0] } == ["v"])
    }

    @Test("A section apply takes its order from the override for any section, Hidden included, and else from the record")
    func orderToApply() {
        let recorded: [MenuBarSection.Name: [String]] = [.visible: ["v"], .hidden: ["h1", "h2"]]
        #expect(MenuBarItemManager.orderToApply(.hidden, override: [.hidden: ["h2", "h1"]], recorded: recorded) == ["h2", "h1"])
        #expect(MenuBarItemManager.orderToApply(.visible, override: [.hidden: ["h2", "h1"]], recorded: recorded) == ["v"])
        #expect(MenuBarItemManager.orderToApply(.alwaysHidden, override: [:], recorded: recorded).isEmpty)
    }

    // MARK: The gates

    @Test("The live gates read a reveal's room from the controller: Organize refuses while room is in force (#132 r3)")
    func roomInForceGate() {
        let manager = MenuBarItemManager(barSettling: BarSettling())
        let controller = RecordingSectionController()
        RulesController.$override.withValue(RulesController.Box(controller: controller)) {
            #expect(!manager.organizeGates().roomInForce)
            controller.roomConcealedIdentifiers = ["com.v1:V1"]
            #expect(manager.organizeGates().roomInForce)
        }
    }

    @Test("Each gate refuses on its own: no Rebrab controller, no writable table, stood down, the screen locked, the bar hidden, room in force")
    func gates() async {
        var gates = Self.open
        #expect(gates.refusal == nil)
        for change in [
            { (gates: inout OrganizeRun.Gates) in gates.underRebrab = false },
            { (gates: inout OrganizeRun.Gates) in gates.canWriteTable = false },
            { (gates: inout OrganizeRun.Gates) in gates.stoodDown = true },
        ] {
            gates = Self.open
            change(&gates)
            #expect(gates.refusal == OrganizeNow.notInControl)
        }
        gates = Self.open
        gates.screenLocked = true
        #expect(gates.refusal == OrganizeNow.screenLocked)
        gates = Self.open
        gates.roomInForce = true
        #expect(gates.refusal == OrganizeNow.roomInForce, "a reveal's room hides Visible items the table still places")
        #expect(gates.undoRefusal == nil, "the undo puts values back with no bar read")
        gates = Self.open
        gates.barHidden = true
        #expect(gates.refusal == HiddenBarGate.refusal.message)
        let manager = MenuBarItemManager(barSettling: BarSettling())
        #expect(await manager.organizeNow(undoManager: nil, gates: gates) == .refused(HiddenBarGate.refusal.message))
        // The undo: a stand-down lets the step go; a lost controller or grant keeps it; a hidden bar doesn't stop it.
        gates = Self.open
        gates.stoodDown = true
        #expect(gates.undoRefusal == .dropped(OrganizeNow.notInControl))
        gates = Self.open
        gates.underRebrab = false
        #expect(gates.undoRefusal == .kept(OrganizeNow.notInControl))
        gates = Self.open
        gates.barHidden = true
        #expect(gates.undoRefusal == nil)
    }

    @Test("In Manual, Organize writes: it's an explicit edit, which the Layout edit store lets write")
    func manualRunWrites() async throws {
        Defaults.set(MenuBarArrangementMode.manual.rawValue, forKey: .menuBarArrangementMode)
        defer { Defaults.set(MenuBarArrangementMode.automatic.rawValue, forKey: .menuBarArrangementMode) }
        #expect(MenuBarPositionStoreProvider.current.refusesOrdering, "Manual's store refuses an automatic write")
        #expect(!ExplicitLayoutEdit.perform { MenuBarPositionStoreProvider.forLayoutEdit.refusesOrdering })
        let fixture = try Fixture.overflowBar()
        defer { fixture.remove() }
        fixture.manual = true
        let (outcome, _) = await fixture.run(recorded: [.visible: ["a", "w", "c", "n"].map(fixture.id)])
        #expect(outcome == .organized(moved: 1, unmoved: 0))
    }

    @Test("While a ⌘-drag isn't recorded yet the record reads as nil, and Organize refuses without writing")
    func recordBehindRefuses() async throws {
        let fixture = try Fixture.overflowBar()
        defer { fixture.remove() }
        let before = fixture.raw()
        let (outcome, _) = await OrganizeRun.run(recorded: { nil }, revisions: { [:] }, revealed: { nil }, repairs: fixture.repairs, environment: fixture.environment())
        #expect(outcome == .refused(OrganizeNow.recordBehind))
        #expect(fixture.raw() == before)
    }

    // MARK: Through OrganizeRun

    @Test("One explicit edit writes exactly the out-of-place item's key; the folded O and Wi-Fi stay; undo restores every byte")
    func runExactAndUndo() async throws {
        let fixture = try Fixture.overflowBar()
        defer { fixture.remove() }
        let before = fixture.raw()
        let (outcome, written) = await fixture.run(recorded: [.visible: ["a", "w", "c", "n", "o"].map(fixture.id) + [fixture.wifi.uniqueIdentifier]])
        #expect(outcome == .organized(moved: 1, unmoved: 0))
        let after = fixture.raw()
        let changed = Fixture.changedKeys(before, after)
        #expect(changed.count == 1 && changed.isSubset(of: [Fixture.key("c"), Fixture.key("w")]), "wrote \(changed.sorted())")
        #expect(after[Fixture.key("o")] == before[Fixture.key("o")], "the folded item it doesn't name stays put")
        #expect(after["module:WiFi"] == before["module:WiFi"])
        #expect(fixture.order(["a", "c", "w", "n"], in: after) == ["a", "w", "c", "n"])

        let undone = try #require(written)
        #expect(await fixture.undo(undone) == .done)
        #expect(fixture.raw() == before, "undo puts the table back byte for byte")
        #expect(fixture.commits == 1, "undo asks MenuBarAgent to consume its write (Opus 2)")
        #expect(fixture.calledOff == 1, "and calls drift correction off (Opus 1)")
        #expect(fixture.refreshes == 1)
    }

    @Test("A revealed section is compared by the drawn bar and writes only its named key; its folded member stays (Opus r2 1)")
    func revealedSectionWritesTarget() async throws {
        let fixture = try Fixture(
            table: [Fixture.key("ho"): 900, Fixture.key("h1"): 600, Fixture.key("h3"): 550, Fixture.key("h2"): 500, "module:Clock": 0],
            bar: Fixture.Bar(apps: [("ho", 300), ("h1", 400), ("h3", 430), ("h2", 460)], chevron: 350)
        )
        defer { fixture.remove() }
        let before = fixture.raw()
        let (outcome, written) = await fixture.run(recorded: [.hidden: ["h1", "ho", "h2", "h3"].map(fixture.id)], revealed: .hidden)
        #expect(outcome == .organized(moved: 1, unmoved: 0))
        #expect(Fixture.changedKeys(before, fixture.raw()) == Set(written?.changed ?? []))
        #expect(Fixture.changedKeys(before, fixture.raw()).count == 1)
        #expect(fixture.raw()[Fixture.key("ho")] == 900)
        #expect(fixture.order(["h1", "h2", "h3"], in: fixture.raw()) == ["h1", "h2", "h3"])
    }

    @Test("A folded, recorded predecessor: the out-of-place item lands after its drawn neighbour, and only its key is written")
    func foldedPredecessor() async throws {
        let fixture = try Fixture(table: [Fixture.key("o"): 900, Fixture.key("a"): 600, Fixture.key("w"): 550, Fixture.key("c"): 500, "module:Clock": 0],
                                  bar: Fixture.Bar(apps: [("o", 300), ("a", 400), ("w", 430), ("c", 460)], chevron: 350))
        defer { fixture.remove() }
        let before = fixture.raw()
        let (outcome, _) = await fixture.run(recorded: [.visible: ["a", "o", "c", "w"].map(fixture.id)])
        #expect(outcome == .organized(moved: 1, unmoved: 0))
        #expect(Fixture.changedKeys(before, fixture.raw()).count == 1)
        #expect(fixture.order(["a", "w", "c"], in: fixture.raw()) == ["a", "c", "w"])
        #expect(fixture.raw()[Fixture.key("o")] == 900)
    }

    @Test("A concealed section, through the app's concealed write: only the out-of-place hidden item's key, and the drawn item stays")
    func concealedExactWrite() async throws {
        let fixture = try Fixture(
            table: [Fixture.key("a"): 600, Fixture.key("h1"): 400, Fixture.key("h3"): 300, Fixture.key("h2"): 200, "module:Clock": 0],
            bar: Fixture.Bar(apps: [("a", 400)]),
            undrawn: ["h1", "h2", "h3"]
        )
        defer { fixture.remove() }
        let before = fixture.raw()
        let (outcome, _) = await fixture.run(recorded: [.hidden: ["h1", "h2", "h3"].map(fixture.id)])
        #expect(outcome == .organized(moved: 1, unmoved: 0))
        let after = fixture.raw()
        #expect(Fixture.changedKeys(before, after).count == 1)
        #expect(after[Fixture.key("a")] == before[Fixture.key("a")])
        #expect(fixture.order(["h1", "h2", "h3"], in: after) == ["h1", "h2", "h3"])
    }

    @Test("A partial run: Visible's item moves, Hidden's is refused by the writer, and the outcome says one moved and one didn't")
    func partialRun() async throws {
        let fixture = try Fixture(
            table: [Fixture.key("a"): 600, Fixture.key("c"): 550, Fixture.key("w"): 500, Fixture.key("h1"): 400, Fixture.key("h3"): 300,
                    Fixture.key("h2"): 200, "module:Clock": 0],
            bar: Fixture.Bar(apps: [("a", 400), ("c", 430), ("w", 460)]),
            undrawn: ["h1", "h2", "h3"]
        )
        defer { fixture.remove() }
        let recorded: [MenuBarSectionName: [String]] = [.visible: ["a", "w", "c"].map(fixture.id), .hidden: ["h1", "h2", "h3"].map(fixture.id)]
        // The writer may change Visible's apps only, as a testing write scope would allow.
        let (outcome, _) = await TestingWriteScope.$locations.withValue(["com.example.a", "com.example.c", "com.example.w"]) {
            await fixture.run(recorded: recorded)
        }
        #expect(outcome == .organized(moved: 1, unmoved: 1))
        #expect(!OrganizeNow.partly(moved: 1, unmoved: 1).message.isEmpty)
    }

    @Test("Under Organize's scope a write that would respace a neighbour is refused whole; without it the neighbour moves (Opus 6)")
    func allowlistRefusesARespace() async throws {
        let table = [Fixture.key("a"): 542.5, Fixture.key("w"): 241.5, Fixture.key("n"): 241, Fixture.key("c"): 236, "module:Clock": 0]
        let bar = Fixture.Bar(apps: [("a", 400), ("w", 460), ("n", 490), ("c", 550)])
        let control = try Fixture(table: table, bar: bar)
        defer { control.remove() }
        await control.writeOrder(["a", "w", "c", "n"], moving: "c", scoped: false)
        #expect(control.raw()[Fixture.key("w")] != 241.5 || control.raw()[Fixture.key("n")] != 241, "control: the respace moves a neighbour")

        let fixture = try Fixture(table: table, bar: bar)
        defer { fixture.remove() }
        let before = fixture.raw()
        await fixture.writeOrder(["a", "w", "c", "n"], moving: "c", scoped: true)
        #expect(fixture.raw() == before, "only C's key may change, and C can't land without a neighbour moving")
    }

    @Test("Organize's scope and ledger stay out of automatic work it schedules, which still writes (Opus r2 4)")
    func automaticWorkLeavesTheScope() async throws {
        final class Seen { var active = true; var report = true }
        let seen = Seen()
        await OrganizeWriteScope.$named.withValue(["x"]) {
            await LayoutApplyReport.$current.withValue(LayoutApplyReport()) {
                await ExplicitLayoutEdit.automaticTask {
                    seen.active = OrganizeWriteScope.active
                    seen.report = LayoutApplyReport.current != nil
                }.value
            }
        }
        #expect(!seen.active)
        #expect(!seen.report)

        let fixture = try Fixture.overflowBar()
        defer { fixture.remove() }
        await OrganizeWriteScope.$named.withValue(["x"]) {
            await ExplicitLayoutEdit.automaticTask { await fixture.patchAsEdit([Fixture.key("a"): 610]) }.value
        }
        #expect(fixture.raw()[Fixture.key("a")] == 610, "work scheduled from inside Organize writes as it would anywhere")
    }

    @Test("A writer that refuses every write is reported as nothing moved, never as already in order (Opus 8)")
    func refusedWritesAreNotInOrder() async throws {
        let fixture = try Fixture.overflowBar()
        defer { fixture.remove() }
        let (outcome, written) = await HiddenBarGate.$barDrawn.withValue({ false }) {
            await fixture.run(recorded: [.visible: ["a", "w", "c", "n"].map(fixture.id)])
        }
        #expect(outcome == .refused(OrganizeNow.nothingMoved))
        #expect(written == nil)
    }

    @Test("In order only when every recorded member was compared: a folded member, one not running and a concealed section it can't read are counted")
    func inOrderCountsWhatItCouldNotCheck() async throws {
        let fixture = try Fixture.overflowBar()
        defer { fixture.remove() }
        let before = fixture.raw()
        let (whole, _) = await fixture.run(recorded: [.visible: ["a", "c", "w", "n"].map(fixture.id)])
        #expect(whole == .alreadyInOrder(unchecked: 0), "every member compared, so the bar is in order")
        let gone = "com.example.gone:Gone"
        let (folded, written) = await fixture.run(recorded: [.visible: ["o", "a", "c", "w", "n"].map(fixture.id) + [gone]])
        #expect(folded == .alreadyInOrder(unchecked: 2), "the folded O and the item whose app isn't running weren't checked")
        #expect(written == nil)
        let (concealed, _) = await fixture.run(recorded: [.visible: ["a", "c", "w", "n"].map(fixture.id), .hidden: ["h1", "h2"]])
        #expect(concealed == .alreadyInOrder(unchecked: 2), "a section with fewer than two members to compare has all of them unchecked")
        #expect(fixture.raw() == before, "nothing is written")
        #expect(OrganizeNow.alreadyInOrder(unchecked: 0).title == String(localized: "Already in order"))
        let partly = OrganizeNow.alreadyInOrder(unchecked: 2)
        #expect(partly.title != String(localized: "Already in order") && partly.message.contains("2"), "\(partly.title): \(partly.message)")
    }

    @Test("With no fresh read of the bar, or one with every member folded, nothing is named and Organize says it couldn't read")
    func unreadableBarRefuses() async throws {
        let fixture = try Fixture.overflowBar()
        defer { fixture.remove() }
        let before = fixture.raw()
        var environment = fixture.environment()
        environment.read = { nil }
        let recorded = [MenuBarSectionName.visible: ["a", "w", "c", "n"].map(fixture.id)]
        let (outcome, _) = await OrganizeRun.run(recorded: { recorded }, revisions: { [:] }, revealed: { nil }, repairs: fixture.repairs, environment: environment)
        #expect(outcome == .refused(OrganizeNow.barUnreadable))
        #expect(fixture.raw() == before)
        let folded = OrganizeRun.plans(recorded: recorded, revealed: nil, read: OrganizeRun.Read(items: [], places: [:], keys: [:], values: ["k": 1]))
        #expect(!folded.compared, "a read with no member to compare can't say the bar is in order")
    }

    @Test("The ledger is Organize's own: a key another writer added meanwhile isn't counted, and undo leaves it (Opus 7)")
    func ledgerIsOrganizesOwn() async throws {
        let fixture = try Fixture.overflowBar()
        defer { fixture.remove() }
        let arrival = "status:com.example.new::New"
        fixture.duringWrite = { fixture.setExternally(arrival, 350) }
        let (_, written) = await fixture.run(recorded: [.visible: ["a", "w", "c", "n"].map(fixture.id)])
        let undone = try #require(written)
        #expect(!undone.changed.contains(arrival))
        #expect(await fixture.undo(undone) == .done)
        #expect(fixture.raw()[arrival] == 350, "an app that arrived during the run keeps its key")
    }

    @Test("An undo after a renumbering that kept the order restores it, with the bar hidden too (Opus r2 1)")
    func undoAfterRenumberingWithTheBarHidden() async throws {
        let fixture = try Fixture.overflowBar()
        defer { fixture.remove() }
        let before = fixture.raw()
        let (_, written) = await fixture.run(recorded: [.visible: ["a", "w", "c", "n"].map(fixture.id)])
        let undone = try #require(written)
        for (key, value) in fixture.raw() where value > 0 { fixture.setExternally(key, value + 0.5) }
        let result = await HiddenBarGate.$barDrawn.withValue({ false }) { await fixture.undo(undone) }
        #expect(result == .done)
        #expect(OrganizeNow.ranked(fixture.raw()) == OrganizeNow.ranked(before), "the earlier order is back")
    }

    @Test("An undo whose writes are all refused keeps its step, says so, and doesn't commit (Opus r2 1)")
    func undoNotWrittenKeepsTheStep() async throws {
        let fixture = try Fixture.overflowBar()
        defer { fixture.remove() }
        let (_, written) = await fixture.run(recorded: [.visible: ["a", "w", "c", "n"].map(fixture.id)])
        let undone = try #require(written)
        let after = fixture.raw()
        let result = await TestingWriteScope.$locations.withValue(["com.example.none"]) { await fixture.undo(undone) }
        #expect(result == .kept(OrganizeNow.undoNotWritten))
        #expect(fixture.raw() == after)
        #expect(fixture.commits == 0)
        #expect(fixture.calledOff == 0)
    }

    @Test("An undo that puts back only some keys commits what landed and keeps its step to finish (Opus r2 1)")
    func undoPartlyKeepsTheStep() async throws {
        let fixture = try Fixture.overflowBar()
        defer { fixture.remove() }
        let before = fixture.raw()
        // As if Organize had moved A and N: their values now, and the earlier ones in the ledger.
        fixture.setExternally(Fixture.key("a"), 610)
        fixture.setExternally(Fixture.key("n"), 440)
        let written = OrganizeNow.Written(
            firstFrom: [Fixture.key("a"): before[Fixture.key("a")], Fixture.key("n"): before[Fixture.key("n")]],
            beforeTable: before, afterTable: fixture.raw()
        )
        let result = await TestingWriteScope.$locations.withValue(["com.example.a"]) { await fixture.undo(written) }
        guard case let .kept(reason, retry?) = result else {
            Issue.record("expected a kept step with a ledger of what's left, got \(result)")
            return
        }
        #expect(reason == OrganizeNow.undoPartly)
        #expect(retry.changed == [Fixture.key("n")], "only what's left")
        #expect(fixture.raw()[Fixture.key("a")] == before[Fixture.key("a")])
        #expect(fixture.raw()[Fixture.key("n")] == 440)
        #expect(fixture.commits == 1)
        #expect(await fixture.undo(retry) == .done, "a retry finishes it")
        #expect(fixture.raw() == before)
        #expect(fixture.commits == 2)
    }

    @Test("A partial undo by order is finished by its retry (Opus r3 F3)")
    func partialUndoByOrderFinishes() async throws {
        let fixture = try Fixture.overflowBar()
        defer { fixture.remove() }
        let before = fixture.raw()
        // As if Organize had moved C right of W and N left of A, then MenuBarAgent renumbered the table, keeping that order.
        fixture.setExternally(Fixture.key("c"), 475)
        fixture.setExternally(Fixture.key("n"), 620)
        let written = OrganizeNow.Written(
            firstFrom: [Fixture.key("c"): before[Fixture.key("c")], Fixture.key("n"): before[Fixture.key("n")]],
            beforeTable: before, afterTable: fixture.raw()
        )
        for (key, value) in fixture.raw() where value > 0 { fixture.setExternally(key, value + 0.5) }
        let result = await TestingWriteScope.$locations.withValue(["com.example.c"]) { await fixture.undo(written) }
        guard case let .kept(_, retry?) = result else {
            Issue.record("expected a kept step with a ledger of what's left, got \(result)")
            return
        }
        #expect(await fixture.undo(retry) == .done)
        #expect(OrganizeNow.ranked(fixture.raw()) == OrganizeNow.ranked(before), "the earlier order is back")
    }

    @Test("An empty table read at undo time is a failed read: the step is kept, nothing commits (Opus r3 F1)")
    func undoWithAnUnreadableTableKeepsTheStep() async throws {
        let fixture = try Fixture.overflowBar()
        defer { fixture.remove() }
        let (_, written) = await fixture.run(recorded: [.visible: ["a", "w", "c", "n"].map(fixture.id)])
        let undone = try #require(written)
        fixture.emptyTable()
        #expect(await fixture.undo(undone) == .kept(OrganizeNow.barUnreadable))
        #expect(fixture.commits == 0)
        #expect(fixture.calledOff == 0)
    }

    @Test("An empty read of what Organize left registers no undo step (Opus r3 F1)")
    func noStepWithoutAnAfterRead() async throws {
        let fixture = try Fixture.overflowBar()
        defer { fixture.remove() }
        fixture.afterWrite = { fixture.emptyTable() }
        let (outcome, written) = await fixture.run(recorded: [.visible: ["a", "w", "c", "n"].map(fixture.id)])
        #expect(outcome == .organized(moved: 1, unmoved: 0))
        #expect(written == nil)
    }

    @Test("An undo once an item Organize moved has moved again is refused, changes nothing, and lets the step go")
    func undoRefusedAfterAMove() async throws {
        let fixture = try Fixture.overflowBar()
        defer { fixture.remove() }
        let (_, written) = await fixture.run(recorded: [.visible: ["a", "w", "c", "n"].map(fixture.id)])
        let undone = try #require(written)
        let key = try #require(undone.changed.first)
        fixture.setExternally(key, 800)
        let moved = fixture.raw()
        #expect(await fixture.undo(undone) == .dropped(OrganizeNow.movedSince))
        #expect(fixture.raw() == moved)
        #expect(fixture.commits == 0)
    }

    // MARK: The undo step

    @Test("An undo step registered from a task reaches Layout's Undo button, and names itself (seen live, #141 round 1)")
    func undoStepReachesTheButton() async throws {
        let undoManager = UndoManager()
        let state = LayoutUndoState(undoManager: undoManager)
        await Task { @MainActor in
            OrganizeRun.registerUndo(Self.sampleWritten, token: OrganizeUndoToken(), undoManager: undoManager, undo: { _ in .done }, redo: {}, notify: { _ in })
        }.value
        for _ in 0 ..< 40 where !state.canUndo {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(state.canUndo)
        #expect(state.undoTitle.contains(OrganizeNow.undoActionName))
    }

    @Test("The undo step keeps its own target alive: an undo manager doesn't retain targets (a freed one crashed the app, live)")
    func undoStepKeepsItsTarget() {
        let undoManager = UndoManager()
        weak var target: OrganizeUndoToken?
        do {
            let token = OrganizeUndoToken()
            target = token
            OrganizeRun.registerUndo(Self.sampleWritten, token: token, undoManager: undoManager, undo: { _ in .done }, redo: {}, notify: { _ in })
        }
        #expect(target != nil, "the step holds its target until it runs or is removed")
        undoManager.removeAllActions()
        #expect(target == nil, "and lets it go with the step")
    }

    @Test("A kept refusal puts the step back with no redo; a dropped one lets it go; neither goes back above a newer step")
    func refusedStepRules() async throws {
        final class Notes { var reasons: [String] = []; var release = false }
        // Kept: the step is back on the undo stack, and no redo is offered.
        let kept = UndoManager()
        let notes = Notes()
        OrganizeRun.registerUndo(Self.sampleWritten, token: OrganizeUndoToken(), undoManager: kept, undo: { _ in .kept("busy") }, redo: {}, notify: { notes.reasons.append($0) })
        kept.undo()
        for _ in 0 ..< 200 where notes.reasons.isEmpty { await Task.yield() }
        #expect(notes.reasons == ["busy"])
        #expect(kept.canUndo && !kept.canRedo)

        // Dropped: nothing is left, and Layout's undo state hears of it (removeAllActions posts nothing).
        let dropped = UndoManager()
        let state = LayoutUndoState(undoManager: dropped)
        OrganizeRun.registerUndo(Self.sampleWritten, token: OrganizeUndoToken(), undoManager: dropped, undo: { _ in .dropped("moved") }, redo: {}, notify: { notes.reasons.append($0) })
        dropped.undo()
        for _ in 0 ..< 200 where notes.reasons.count < 2 { await Task.yield() }
        #expect(!dropped.canUndo && !dropped.canRedo)
        for _ in 0 ..< 40 where state.canRedo { try await Task.sleep(for: .milliseconds(25)) }
        #expect(!state.canRedo, "Layout's Redo button turns off")

        // A newer step registered while the undo waited: the kept step doesn't go back above it.
        let newer = UndoManager()
        OrganizeRun.registerUndo(Self.sampleWritten, token: OrganizeUndoToken(), undoManager: newer, undo: { _ in
            while !notes.release { await Task.yield() }
            return .kept("busy")
        }, redo: {}, notify: { notes.reasons.append($0) })
        newer.undo()
        let other = OrganizeUndoToken()
        newer.beginUndoGrouping()
        newer.registerUndo(withTarget: other) { _ in }
        newer.setActionName("Move")
        newer.endUndoGrouping()
        notes.release = true
        for _ in 0 ..< 200 where notes.reasons.count < 3 { await Task.yield() }
        #expect(newer.undoActionName == "Move", "the newer step stays on top")
        #expect(notes.reasons.last == OrganizeNow.undoSuperseded, "no \"try again\" for a step that's let go")
        newer.undo()
        #expect(!newer.canUndo, "and the refused step wasn't put back beneath or above it")
    }

    @Test("A kept step with a ledger of what's left goes back with that ledger: the next Undo gets the retry")
    func keptRetryIsTheNextStep() async {
        final class Seen { var ledgers: [OrganizeNow.Written] = [] }
        let seen = Seen()
        let undoManager = UndoManager()
        let left = OrganizeNow.Written(firstFrom: ["n": 3], beforeTable: ["n": 3], afterTable: ["n": 4])
        OrganizeRun.registerUndo(Self.sampleWritten, token: OrganizeUndoToken(), undoManager: undoManager, undo: { written in
            seen.ledgers.append(written)
            return seen.ledgers.count == 1 ? .kept(OrganizeNow.undoPartly, retry: left) : .done
        }, redo: {}, notify: { _ in })
        undoManager.undo()
        for _ in 0 ..< 200 where !(seen.ledgers.count == 1 && undoManager.canUndo) { await Task.yield() }
        undoManager.undo()
        for _ in 0 ..< 200 where seen.ledgers.count < 2 { await Task.yield() }
        #expect(seen.ledgers == [Self.sampleWritten, left])
    }

    @Test("Organize's read places items by the displays it's given, not the Mac's main display")
    func readUsesItsDisplays() {
        let item = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.a"), title: "A", instanceIndex: 0), windowID: 3, ownerPID: 7,
            sourcePID: 7, bounds: CGRect(x: 500, y: 0, width: 24, height: 24), title: "A", isOnScreen: true
        )
        func read(_ displays: [CGRect]) -> OrganizeRun.Read {
            OrganizeRun.Read(items: [item], places: [item.uniqueIdentifier: .bar], keys: [:], values: [:], displays: displays)
        }
        #expect(read(TestBar.displays).drawn == [item])
        #expect(read(TestBar.elsewhere).drawn.isEmpty, "its centre is on no display it was given")
    }

    static let sampleWritten = OrganizeNow.Written(firstFrom: ["k": 1], beforeTable: ["k": 1], afterTable: ["k": 2])

    // MARK: Fixture

    /// Every item and the Clock sit within the first 1000 points of a bar. Organize's read (OrganizeRun.Read.drawn) leaves out
    /// an item whose centre is on no display, so the read is given a fixed one (TestBar), not the Mac's main display: CI's
    /// runner has one 1024-point screen, where an item further right counted as parked (#276).
    @MainActor
    final class Fixture {
        let repairs = RepairOrchestrator()
        let manager = MenuBarItemManager(barSettling: BarSettling())
        let wifi = MenuBarItem(
            tag: MenuBarItemTag(namespace: .menuBarAgent, title: "com.apple.menuextra.wifi", instanceIndex: 0),
            windowID: 13101, ownerPID: 1, sourcePID: nil,
            bounds: CGRect(x: 710, y: 0, width: 24, height: 24), title: "com.apple.menuextra.wifi", isOnScreen: true
        )
        private(set) var items: [MenuBarItem]
        private(set) var commits = 0
        private(set) var calledOff = 0
        private(set) var refreshes = 0
        /// Runs inside the first section write, as another writer would.
        var duringWrite: (() -> Void)?
        /// Runs after each section write.
        var afterWrite: (() -> Void)?
        /// The store as Manual arrangement gives it: read-only outside an explicit edit (MenuBarPositionStoreProvider).
        var manual = false
        private var recorded: [MenuBarSectionName: [String]] = [:]
        private let bar: Bar
        private let placing: MechanismPositionStore
        private let preferences: InMemoryPreferences
        private let directory: URL

        static func key(_ name: String) -> String {
            "status:com.example.\(name)::\(name.uppercased())"
        }

        /// A, C, W, N drawn, O folded behind macOS's overflow at the left, and Wi-Fi.
        static func overflowBar() throws -> Fixture {
            try Fixture(
                table: [key("o"): 900, key("a"): 600, key("c"): 550, key("w"): 500, key("n"): 450, "module:WiFi": 220.5, "module:Clock": 0],
                bar: Bar(apps: [("o", 300), ("a", 400), ("c", 430), ("w", 460), ("n", 490)], chevron: 350, wifi: true),
                withWiFi: true
            )
        }

        init(table: [String: Double], bar: Bar, undrawn: [String] = [], withWiFi: Bool = false) throws {
            self.bar = bar
            directory = FileManager.default.temporaryDirectory.appending(path: "OrganizeNowTests-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            preferences = InMemoryPreferences([
                .menuBar(home: "/nonexistent"): [PositionTable.preferenceKey: .dictionary(table.mapValues(PlistValue.real))],
            ])
            let control = MenuBarController(
                stateDirectory: directory, preferences: preferences, home: "/nonexistent",
                lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: bar, requiresGrants: false
            )
            placing = MechanismPositionStore(mechanism: MenuBarMechanism(testing: control))
            items = bar.apps.map { Self.app($0.0, x: $0.1) } + undrawn.enumerated().map { Self.app($1, x: 100 + Double($0) * 30) }
            if withWiFi { items.append(wifi) }
        }

        func remove() {
            try? FileManager.default.removeItem(at: directory)
        }

        func id(_ name: String) -> String {
            items.first { $0.tag.title == name.uppercased() }?.uniqueIdentifier ?? name
        }

        func raw() -> [String: Double] {
            guard let table = try? PositionTable(plist: preferences.externalRead(PositionTable.preferenceKey, in: .menuBar(home: "/nonexistent")))
            else { return [:] }
            return Dictionary(uniqueKeysWithValues: table.keys.compactMap { key in table[key].map { (key.rawValue, $0) } })
        }

        /// Another process writing one key.
        func setExternally(_ key: String, _ value: Double) {
            let container = PreferenceContainer.menuBar(home: "/nonexistent")
            guard case var .dictionary(entries)? = preferences.externalRead(PositionTable.preferenceKey, in: container) else { return }
            entries[key] = .real(value)
            try? preferences.write(.dictionary(entries), forKey: PositionTable.preferenceKey, in: container)
        }

        /// The table as a failed read sees it: empty.
        func emptyTable() {
            try? preferences.write(.dictionary([:]), forKey: PositionTable.preferenceKey, in: .menuBar(home: "/nonexistent"))
        }

        static func changedKeys(_ before: [String: Double], _ after: [String: Double]) -> Set<String> {
            Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }
        }

        /// The named apps left to right by their values.
        func order(_ names: [String], in values: [String: Double]) -> [String] {
            names.sorted { (values[Self.key($0)] ?? 0) > (values[Self.key($1)] ?? 0) }
        }

        private var store: PermittedPositionStore {
            PermittedPositionStore(wrapping: manual && !ExplicitLayoutEdit.isActive ? ReadOnlyPositionStore(wrapping: placing) : placing)
        }

        /// One explicit order write moving one item, as Organize's section writes are, with or without Organize's scope.
        func writeOrder(_ names: [String], moving name: String, scoped: Bool) async {
            let lane = RepairLane()
            guard let hold = await lane.enter(.authoredOrderApply, priority: .user) else { return }
            defer { lane.leave(hold) }
            let moved: Set<String> = [MenuBarItemTag.canonicalPersistentIdentifier(id(name))]
            let order = names.map(id)
            ExplicitLayoutEdit.perform {
                EditScope.carrying(moved) {
                    OrganizeWriteScope.$named.withValue(scoped ? moved : nil) {
                        OrganizeWriteScope.$resolved.withValue([Self.key(name)]) {
                            _ = store.applyOrder(desiredOrder: order, liveItems: items, experimentalSystemItemHiding: false, permit: StoreWritePermit(hold))
                        }
                    }
                }
            }
        }

        /// A patch as an explicit edit, under a lane hold.
        func patchAsEdit(_ values: [String: Double]) async {
            let lane = RepairLane()
            guard let hold = await lane.enter(.authoredOrderApply, priority: .user) else { return }
            defer { lane.leave(hold) }
            ExplicitLayoutEdit.perform { _ = store.patchPositions(values, permit: StoreWritePermit(hold)) }
        }

        func run(recorded: [MenuBarSectionName: [String]], revealed: MenuBarSectionName? = nil) async -> (OrganizeRun.Outcome, OrganizeNow.Written?) {
            self.recorded = recorded
            return await OrganizeRun.run(recorded: { recorded }, revisions: { [:] }, revealed: { revealed }, repairs: repairs, environment: environment())
        }

        func undo(_ written: OrganizeNow.Written) async -> OrganizeRun.UndoResult {
            await OrganizeRun.undo(written, gates: OrganizeNowTests.open, repairs: repairs, environment: environment())
        }

        func environment() -> OrganizeRun.Environment {
            OrganizeRun.Environment(
                store: { self.store },
                read: { self.read() },
                write: { section, path, read, permit in
                    self.duringWrite?()
                    self.duringWrite = nil
                    switch path {
                    case let .drawn(orderOverride, _):
                        // The order the app's section apply takes, from the path's override.
                        let order = MenuBarItemManager.orderToApply(section, override: orderOverride, recorded: self.recorded)
                        _ = self.store.applyOrder(desiredOrder: order, liveItems: read.items, experimentalSystemItemHiding: false, permit: permit)
                    case let .concealed(order):
                        // The app's own concealed write, on the target Organize passes (writeConcealedOrderNow's core).
                        _ = self.manager.writeConcealedOrder(order, members: Set(order), of: section, pairing: read.items, store: self.store, permit: permit)
                    }
                    self.afterWrite?()
                },
                commit: { self.commits += 1 },
                callOffDrift: { self.calledOff += 1 },
                refreshCache: { self.refreshes += 1 }
            )
        }

        /// The read the app takes: the bar's snapshot and the table, placed and keyed by the store from that read alone.
        private func read() -> OrganizeRun.Read? {
            guard let snapshot = try? bar.snapshot(), let table = placing.readTable() else { return nil }
            let places = placing.barRead(of: items, snapshot: snapshot, table: table).places
            let keys = Dictionary(items.compactMap { item in
                placing.resolve(item, in: table, peers: items, forWriting: false, snapshot: snapshot).map { (item.canonicalIdentifier, $0.rawValue) }
            }, uniquingKeysWith: { first, _ in first })
            return OrganizeRun.Read(items: items, places: places, keys: keys, values: raw(), displays: TestBar.displays)
        }

        private static func app(_ name: String, x: Double) -> MenuBarItem {
            MenuBarItem(
                tag: MenuBarItemTag(namespace: .string("com.example.\(name)"), title: name.uppercased(), instanceIndex: 0),
                windowID: CGWindowID(x * 10) + 1, ownerPID: 100, sourcePID: Bar.pid(name),
                bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: name.uppercased(), isOnScreen: true
            )
        }

        /// The apps drawn at their x, an optional overflow chevron and Wi-Fi, and the Clock.
        struct Bar: BarReading {
            var apps: [(String, Double)]
            var chevron: Double?
            var wifi = false

            nonisolated static func pid(_ name: String) -> Int32 {
                999_000 + (["a": 251, "c": 252, "w": 253, "n": 254, "o": 255, "u": 256, "h1": 257, "h2": 258, "h3": 259, "ho": 260, "x": 261][name] ?? 250)
            }

            func snapshot() throws -> MenuBarSnapshot {
                var drawn = apps.map { name, x in
                    DrawnItem(
                        kind: .statusItem, frame: CGRect(x: x, y: 0, width: 24, height: 24), ownerPID: Self.pid(name),
                        bundleID: "com.example.\(name)", bundlePath: "/Applications/\(name).app", executableName: name
                    )
                }
                if let chevron {
                    drawn.append(DrawnItem(kind: .overflowIndicator, frame: CGRect(x: chevron, y: 0, width: 18, height: 24), ownerPID: 1))
                }
                if wifi {
                    drawn.append(DrawnItem(kind: .systemItem, frame: CGRect(x: 710, y: 0, width: 24, height: 24), ownerPID: 1, identifier: "com.apple.menuextra.wifi"))
                }
                drawn.append(DrawnItem(kind: .systemItem, frame: CGRect(x: 801.5, y: 0, width: 198.5, height: 24), ownerPID: 1, identifier: "com.apple.menuextra.clock"))
                return MenuBarSnapshot(agentPID: 1, barFrame: nil, items: drawn.sorted { $0.frame.minX < $1.frame.minX }.enumerated().map { index, item in
                    var item = item
                    item.childIndex = index
                    return item
                })
            }

            func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot {
                try snapshot()
            }
        }
    }
}
