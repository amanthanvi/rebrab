//
//  PresentPlacementTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

// MARK: - Doubles

/// A hiding backend that records each plan and presenting set it is handed, in Standard or Per-app.
@MainActor
private final class PresentHider: SectionHiding {
    var unavailableReason: String?
    var isPerApp = false
    var perAppHidden: Set<String> = []
    var perAppUntracked: Set<String> = []
    var perAppChangedExternally: Set<String> = []
    private(set) var hidden: [Set<String>] = []
    private(set) var presented: [Set<String>] = []

    func userWantsHidden(_: Set<String>) { /* Not part of a Present. */ }

    func apply(_ plan: HidingPlan, presenting: Set<String>) async -> HidingApplyOutcome {
        hidden.append(plan.hiddenApps)
        presented.append(presenting)
        if isPerApp { perAppHidden = plan.hiddenApps.subtracting(presenting) }
        return .applied(plan)
    }
}

/// The app side, with its two doors to the order table trapped: `restoreOrder` (a reveal's order restore, through
/// RevealTurns) and `orderDidCommit` (the item manager adopting the record, then applySectionItemOrder). The controller
/// reaches the table, applySectionItemOrder and writeConcealedOrder only through them. While `armed`, a call through
/// either fails the test.
@MainActor
private final class TrappedContext: SectionControlContext {
    var liveItems: [MenuBarItem] = []
    var savedSectionOrder: [String: [String]] = [:]
    var tempShowInterval: TimeInterval = 1
    var lockedSections: Set<MenuBarSectionName> = []
    var armed = false
    private(set) var doors: [String] = []
    private(set) var hidingChanges = 0
    private(set) var endedPresentations: [String] = []
    private var opened: Set<String> = []

    func isMenuOpen(forItem _: String) async -> Bool {
        false
    }

    func hidingDidChange() {
        hidingChanges += 1
    }

    func revealWillStart(alreadyRevealed _: Bool) { /* Not part of a Present. */ }

    func restoreOrder(revealing section: MenuBarSectionName) async {
        door("restoreOrder(\(section))")
    }

    func orderDidCommit() {
        door("orderDidCommit")
    }

    private func door(_ name: String) {
        doors.append(name)
        if armed { Issue.record("\(name) was reached during a Present") }
    }

    func grant(_ key: String) {
        opened.insert(key)
    }

    func isOpenedItem(_ key: String) -> Bool {
        opened.contains(key)
    }

    func presentationEnded(_ key: String, grantID _: UInt64?) {
        endedPresentations.append(key)
        opened.remove(key)
    }
}

// MARK: - The bar

/// Three Visible items, A, B and C, and two Hidden ones, P and Q, each its own app. Values in the order table are
/// higher further left; P's key sits between A's and B's, so presenting P draws it there, among Visible items.
@MainActor
private final class PresentBar {
    static let a = "com.example.a:A", b = "com.example.b:B", c = "com.example.c:C"
    static let p = "com.example.p:P", q = "com.example.q:Q", n = "com.example.n:N"
    static let saved = ["visible": [a, b, c], "hidden": [p, q]]

    let controller: RebrabSectionController
    let hider = PresentHider()
    let context = TrappedContext()
    let defaults: UserDefaults
    /// The order table as macOS keeps it, by canonical identifier. Only the events write it here, as macOS would.
    var table: [String: Double] = [a: 600, p: 550, b: 500, c: 400, q: 300]
    /// Where each item is drawn: within the first 1000 points of the fixed bar Organize's read is given (TestBar), which leaves
    /// out an item whose centre is on no display.
    var x: [String: CGFloat] = [a: 400, p: 430, b: 460, c: 490, q: 520]

    /// seeds: whether to save the starting record first; a relaunch reads what the last run left.
    init(perApp: Bool, defaults: UserDefaults, seeds: Bool = true) {
        hider.isPerApp = perApp
        self.defaults = defaults
        context.savedSectionOrder = Self.saved
        context.tempShowInterval = 0
        // Saved before the controller starts, so there are bytes to compare from the first look.
        if seeds { SectionLayoutRecord(savedOrder: Self.saved).save(to: defaults) }
        controller = RebrabSectionController(context: context, hider: hider, defaults: defaults, ownBundleIDs: ["com.rebrab"])
        context.liveItems = [Self.a, Self.p, Self.b, Self.c, Self.q].map { item($0) }
    }

    func item(_ identifier: String) -> MenuBarItem {
        let (bundle, title) = Self.parts(identifier)
        let left = x[identifier] ?? 0
        return MenuBarItem(
            tag: MenuBarItemTag(namespace: .string(bundle), title: title, instanceIndex: 0),
            windowID: CGWindowID(left) + 1, ownerPID: 100, sourcePID: 200,
            bounds: CGRect(x: left, y: 0, width: 24, height: 24), title: title, isOnScreen: true
        )
    }

    static func parts(_ identifier: String) -> (String, String) {
        let split = identifier.split(separator: ":", maxSplits: 1).map(String.init)
        return (split[0], split[1])
    }

    var recordBytes: Data? {
        defaults.data(forKey: SectionLayoutRecord.defaultsKey)
    }

    /// The items drawn now, left to right: every Visible item, and a Hidden one only while it is presented.
    func drawn(presenting: Bool) -> [MenuBarItem] {
        let shown = [Self.a, Self.b, Self.c] + (presenting ? [Self.p] : [])
        return MenuBarItem.sortByLeadingEdge(context.liveItems.filter { shown.contains($0.uniqueIdentifier) })
    }

    /// One fresh Organize read of this bar, with P on the bar while it is presented.
    func organizeRead(presenting: Bool) -> OrganizeRun.Read {
        let drawn = Set(drawn(presenting: presenting).map(\.uniqueIdentifier))
        let items = context.liveItems
        return OrganizeRun.Read(
            items: items,
            places: Dictionary(uniqueKeysWithValues: items.map { ($0.uniqueIdentifier, drawn.contains($0.uniqueIdentifier) ? MechanismPositionStore.BarPlace.bar : .hidden) }),
            keys: Dictionary(uniqueKeysWithValues: items.map { ($0.canonicalIdentifier, "status:\($0.canonicalIdentifier)") }),
            values: Dictionary(uniqueKeysWithValues: table.map { ("status:\($0.key)", $0.value) }),
            displays: TestBar.displays
        )
    }
}

// MARK: - Tests

/// Present (#184, v1): a hidden item shows where it is in the menu bar, with the rest of its app's items, and the conceal
/// puts back only the hiding. Nothing in a Present's lifetime writes the order table or the layout record, so whatever
/// happens meanwhile ends as it would have without the Present.
@MainActor
@Suite("Present shows an item where it is and writes no order (#184)", .serialized, .timeLimit(.minutes(1)))
struct PresentPlacementTests {
    private let suites = ScratchSuites(prefix: "PresentPlacementTests")

    /// What can happen between a Present and its conceal. A later placement that writes ("end", "start") has to pass
    /// this same harness, plus a crash between its move and its move-back (`crashMidPresent` below), before it comes in.
    nonisolated enum Between: String, CaseIterable, CustomTestStringConvertible {
        case nothing, renumber, arrival, dragOfAnother, dragOfPresented, profileApply, organize, appQuit

        var testDescription: String {
            rawValue
        }
    }

    /// Where a run ends: the table, the record, the doors to the table the controller went through, and the hiding in
    /// force. Two runs are two controllers, whose encodings of the same record can order its keys differently, so the
    /// harness compares records as values; within one run the bytes are compared (presentWritesNothing).
    struct Outcome: Equatable {
        var table: [String: Double]
        var record: SectionLayoutRecord?
        var doors: [String]
        var hidden: Set<String>?
    }

    private func bar(perApp: Bool) throws -> PresentBar {
        try PresentBar(perApp: perApp, defaults: #require(suites.make()))
    }

    /// One event, as macOS or the person makes it: macOS writes the table, and the app reports what it saw.
    private func happen(_ event: Between, on bar: PresentBar, presenting: Bool) async {
        typealias B = PresentBar
        let controller = bar.controller
        switch event {
        case .nothing:
            break
        case .renumber:
            // MenuBarAgent renumbers the values and keeps their order.
            bar.table = bar.table.mapValues { $0 * 2 + 7 }
        case .arrival:
            bar.table[B.n] = 450
            bar.x[B.n] = 475
            bar.context.liveItems.append(bar.item(B.n))
        case .dragOfAnother:
            // A ⌘-drag puts B before A; macOS writes both keys and the app adopts the order it sees.
            (bar.table[B.a], bar.table[B.b]) = (bar.table[B.b], bar.table[B.a])
            controller.adoptObservedOrder([.visible: [B.b, B.a, B.c]])
        case .dragOfPresented:
            // A ⌘-drag of the presented item itself, after C: it lands in Visible, and the conceal must leave it there.
            bar.table[B.p] = 350
            _ = ExplicitLayoutEdit.perform { controller.setSection(.visible, identifier: B.p) }
            controller.adoptObservedOrder([.visible: [B.a, B.b, B.c, B.p]])
        case .profileApply:
            ExplicitLayoutEdit.perform {
                controller.applyProfileLayout(
                    itemSectionMap: [B.a: "hidden"],
                    itemOrder: ["visible": [B.b, B.c], "hidden": [B.a, B.p, B.q]]
                )
            }
        case .organize:
            let (plans, _) = OrganizeRun.plans(
                recorded: controller.sectionItemOrder, revealed: controller.revealedSection, read: bar.organizeRead(presenting: presenting)
            )
            #expect(plans.values.allSatisfy { $0.outOfPlace.isEmpty }, "Organize names nothing, so it writes nothing")
        case .appQuit:
            bar.context.liveItems.removeAll { $0.uniqueIdentifier == B.p }
        }
        await controller.applyNow()
    }

    /// One run: settle, Present P if asked, the event, the conceal, settle.
    private func run(_ event: Between, presenting: Bool, perApp: Bool) async throws -> Outcome {
        let bar = try bar(perApp: perApp)
        await bar.controller.applyNow()
        if presenting {
            bar.controller.revealItemTemporarily(PresentBar.p)
            await bar.controller.applyNow()
        }
        await happen(event, on: bar, presenting: presenting)
        if presenting {
            bar.controller.concealTemporarilyRevealedItem(PresentBar.p)
        }
        await bar.controller.applyNow()
        return Outcome(table: bar.table, record: SectionLayoutRecord.load(from: bar.defaults), doors: bar.context.doors, hidden: bar.hider.hidden.last)
    }

    @Test(
        "Whatever happens during a Present ends as it would have without it: the same table, record and hiding",
        arguments: Between.allCases, [false, true]
    )
    func harness(_ event: Between, perApp: Bool) async throws {
        let without = try await run(event, presenting: false, perApp: perApp)
        let with = try await run(event, presenting: true, perApp: perApp)
        #expect(with == without, "\(event), \(perApp ? "Per-app" : "Standard")")
    }

    @Test("Present then conceal leaves the table and the record byte for byte as they were", arguments: [false, true])
    func presentWritesNothing(perApp: Bool) async throws {
        let bar = try bar(perApp: perApp)
        await bar.controller.applyNow()
        let table = bar.table, record = bar.recordBytes
        #expect(record != nil, "the record is saved before the Present, so the comparison isn't of two empty values")
        let doors = bar.context.doors

        bar.controller.revealItemTemporarily(PresentBar.p)
        await bar.controller.applyNow()
        bar.controller.concealTemporarilyRevealedItem(PresentBar.p)
        await bar.controller.applyNow()

        #expect(bar.table == table)
        #expect(bar.recordBytes == record)
        #expect(bar.context.doors == doors)
        // The one thing a Present changes is the hiding: P's app is let through, then hidden again. In Per-app that is
        // its trackedApplications switch, on and then off.
        #expect(Self.steps(bar.hider.hidden) == [["com.example.p", "com.example.q"], ["com.example.q"], ["com.example.p", "com.example.q"]])
        #expect(Self.steps(bar.hider.presented) == [[], ["com.example.p"], []])
        if perApp { #expect(bar.hider.perAppHidden == ["com.example.p", "com.example.q"]) }
    }

    /// A run of applies as its distinct steps: an apply asked for twice can run twice with the same sets.
    private static func steps(_ sets: [Set<String>]) -> [Set<String>] {
        sets.reduce(into: []) { steps, set in
            if steps.last != set { steps.append(set) }
        }
    }

    @Test("No door to the order table is reached between a Present and its conceal, by the Present or its timer")
    func trappedWriters() async throws {
        let bar = try bar(perApp: false)
        await bar.controller.applyNow()
        bar.context.armed = true
        bar.controller.revealItemTemporarily(PresentBar.p)
        bar.controller.scheduleTemporaryItemConceal(PresentBar.p)
        await bar.controller.applyNow()
        #expect(bar.controller.presenting == [PresentBar.p])
        // The timer ends it: no menu opened, and the interval (one second at least) passes.
        for _ in 0 ..< 40 where !bar.controller.presenting.isEmpty {
            try await Task.sleep(for: .milliseconds(100))
        }
        await bar.controller.applyNow()
        #expect(bar.controller.presenting.isEmpty)
        #expect(bar.context.endedPresentations == [PresentBar.p])
        bar.context.armed = false
        // Each hiding change still reaches the app (hidingDidChange). There, in Automatic arrangement, it starts the
        // post-restriction repair, which writes only Rebrab's own keys (MB-SEC-037, AutomaticWriteKeysTests).
        #expect(bar.context.hidingChanges >= 2)
    }

    @Test("Organize during a Present, with the presented Hidden item drawn among Visible ones, names nothing")
    func organizeDuringPresent() throws {
        let bar = try bar(perApp: false)
        bar.controller.revealItemTemporarily(PresentBar.p)
        let read = bar.organizeRead(presenting: true)
        #expect(read.drawn.map(\.uniqueIdentifier) == [PresentBar.a, PresentBar.p, PresentBar.b, PresentBar.c])
        let (plans, compared) = OrganizeRun.plans(recorded: bar.controller.sectionItemOrder, revealed: nil, read: read)
        #expect(compared, "Visible was compared, so 'nothing out of place' is a finding, not a blank")
        #expect(plans.values.allSatisfy { $0.outOfPlace.isEmpty })
    }

    @Test("Drift correction during a Present, in the same bar, takes the presented item for no drift and starts no pass")
    func driftDuringPresent() throws {
        let bar = try bar(perApp: false)
        let recorded = bar.controller.sectionItemOrder[.visible] ?? []
        let displays = [CGRect(x: 0, y: 0, width: 1600, height: 1000)]
        var baseline = DriftCorrection.Baseline()
        let before = try #require(DriftCorrection.look(of: bar.drawn(presenting: false), recorded: recorded, displays: displays))
        #expect(baseline.observe(before, recorded: recorded) == nil)
        #expect(baseline.hasAgreed)
        let during = try #require(DriftCorrection.look(of: bar.drawn(presenting: true), recorded: recorded, displays: displays))
        #expect(during.members == [PresentBar.a, PresentBar.b, PresentBar.c], "a Hidden item isn't a Visible member")
        #expect(baseline.observe(during, recorded: recorded) == nil)
        #expect(DriftCorrection.misplaced(recorded: recorded, drawn: during.sequence) == nil)
    }

    @Test("A ⌘-drag during a Present stands, and the conceal writes nothing", arguments: [false, true])
    func dragStands(ofPresented: Bool) async throws {
        let bar = try bar(perApp: false)
        await bar.controller.applyNow()
        bar.controller.revealItemTemporarily(PresentBar.p)
        await bar.controller.applyNow()
        await happen(ofPresented ? .dragOfPresented : .dragOfAnother, on: bar, presenting: true)
        let table = bar.table, record = bar.recordBytes, doors = bar.context.doors
        bar.controller.concealTemporarilyRevealedItem(PresentBar.p)
        await bar.controller.applyNow()
        #expect(bar.table == table)
        #expect(bar.recordBytes == record)
        #expect(bar.context.doors == doors)
        if ofPresented {
            #expect(bar.controller.section(for: PresentBar.p) == .visible)
            #expect(bar.hider.hidden.last == ["com.example.q"], "the dragged item stays shown after the conceal")
        } else {
            #expect(bar.controller.sectionItemOrder[.visible] == [PresentBar.b, PresentBar.a, PresentBar.c])
        }
    }

    @Test("A profile apply during a Present stands, and the conceal applies the new plan")
    func profileStands() async throws {
        let bar = try bar(perApp: false)
        await bar.controller.applyNow()
        bar.controller.revealItemTemporarily(PresentBar.p)
        await bar.controller.applyNow()
        await happen(.profileApply, on: bar, presenting: true)
        #expect(bar.hider.hidden.last == ["com.example.a", "com.example.q"], "P stays shown until the conceal")
        let record = bar.recordBytes, doors = bar.context.doors
        bar.controller.concealTemporarilyRevealedItem(PresentBar.p)
        await bar.controller.applyNow()
        #expect(bar.recordBytes == record)
        #expect(bar.context.doors == doors)
        #expect(bar.controller.section(for: PresentBar.a) == .hidden)
        #expect(bar.hider.hidden.last == ["com.example.a", "com.example.p", "com.example.q"])
    }

    @Test("A Present that never ends, as in a crash, leaves the next launch the record it had")
    func crashMidPresent() async throws {
        let defaults = try #require(suites.make())
        var bar: PresentBar? = PresentBar(perApp: false, defaults: defaults)
        await bar?.controller.applyNow()
        let record = bar?.recordBytes
        bar?.controller.revealItemTemporarily(PresentBar.p)
        await bar?.controller.applyNow()
        bar = nil
        let relaunched = PresentBar(perApp: false, defaults: defaults, seeds: false)
        await relaunched.controller.applyNow()
        #expect(relaunched.recordBytes == record)
        #expect(relaunched.controller.presenting.isEmpty)
        #expect(relaunched.hider.hidden.last == ["com.example.p", "com.example.q"], "P is hidden again at launch")
    }

    @Test("Behind a lock, the conceal ends the Present's own grant, and nothing more is let through meanwhile")
    func lockedPresentEndsItsGrant() async throws {
        let bar = try bar(perApp: false)
        bar.context.lockedSections = [.hidden]
        await bar.controller.applyNow()
        // Not granted: the plan's backstop presents nothing (unlockedPresenting), though the call came.
        bar.controller.revealItemTemporarily(PresentBar.q)
        await bar.controller.applyNow()
        #expect(bar.hider.presented.last == [])
        #expect(bar.hider.hidden.last == ["com.example.p", "com.example.q"])
        bar.controller.concealTemporarilyRevealedItem(PresentBar.q)

        // Granted: only P's app is let through, and the conceal ends the grant.
        bar.context.grant(PresentBar.p)
        bar.controller.revealItemTemporarily(PresentBar.p)
        await bar.controller.applyNow()
        #expect(bar.hider.presented.last == ["com.example.p"])
        bar.controller.concealTemporarilyRevealedItem(PresentBar.p)
        await bar.controller.applyNow()
        #expect(bar.context.endedPresentations == [PresentBar.q, PresentBar.p])
        #expect(!bar.context.isOpenedItem(PresentBar.p))
        #expect(bar.hider.hidden.last == ["com.example.p", "com.example.q"])
    }

    // A folded tile is refused before any open method runs: #160's RevealLockFoldedTests and FoldedControlsTests, cited
    // rather than repeated (plan §6, test 8).
}
