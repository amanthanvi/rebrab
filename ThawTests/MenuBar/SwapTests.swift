//
//  SwapTests.swift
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

/// Swapping back trades the sections back, and the departing items come back at the places they never left (MB-SEC-046,
/// rounds 4 and 5 on #62).
@Suite("Swap back sections")
struct SwapSectionsTests {
    private let before = ["a": "visible", "b": "visible", "h": "hidden", "u": "hidden"]
    private let swapped = ["a": "hidden", "b": "hidden", "h": "visible", "u": "visible"]
    private let orderBefore = ["visible": ["a", "b"], "hidden": ["h", "u"]]
    private var memory: SwapMemory {
        SwapMemory(sectionsBefore: before, sectionsSwapped: swapped, orderBefore: orderBefore)
    }

    @Test("Only items still where the swap put them go back; ones the user moved, or that appeared, keep their section")
    func sections() {
        // While swapped, the user put b back in Visible and u in Hidden, and n appeared in Visible.
        let current = ["a": "hidden", "b": "visible", "h": "visible", "u": "hidden", "n": "visible"]
        let trade = SwapSections.tradeBack(memory, sectionMap: current, order: ["visible": ["h", "b", "n"], "hidden": ["a", "u"]])
        #expect(trade.sectionMap == ["a": "visible", "b": "visible", "h": "hidden", "u": "hidden", "n": "visible"])
        #expect(trade.order["visible"] == ["a", "b", "n"], "a goes back before its neighbour from before the swap")
        #expect(trade.order["hidden"] == ["h", "u"])
    }

    @Test("An item the user moved or assigned while swapped isn't traded, even if it is still where the swap put it")
    func protectedItemsStay() {
        var memory = memory
        memory.movedByUser = ["a"]
        let trade = SwapSections.tradeBack(memory, sectionMap: swapped, order: ["visible": ["h", "u"], "hidden": ["a", "b"]])
        #expect(trade.sectionMap["a"] == "hidden")
        #expect(trade.sectionMap["b"] == "visible")
        let keeping = SwapSections.tradeBack(self.memory, sectionMap: swapped, order: ["visible": ["h", "u"], "hidden": ["a", "b"]], keeping: ["u"])
        #expect(keeping.sectionMap["u"] == "visible" && keeping.sectionMap["h"] == "hidden", "a kept item stays too")
    }

    @Test("Each section keeps its order now, and an item coming back goes next to its neighbour from before the swap")
    func order() {
        let reference = ["c", "a3", "a2", "a1"]
        #expect(SwapSections.merged(["c"], inserting: ["a1", "a2", "a3"], reference: reference) == ["c", "a3", "a2", "a1"])
        #expect(SwapSections.merged(["n", "c"], inserting: ["a1", "a2", "a3"], reference: reference) == ["n", "c", "a3", "a2", "a1"])
        #expect(SwapSections.merged(["x", "a1"], inserting: ["a2"], reference: reference) == ["x", "a2", "a1"])
        #expect(SwapSections.merged(["x"], inserting: ["new"], reference: reference) == ["x", "new"])
    }

    @Test("The sections come from the section record; the cache only adds what the record doesn't list")
    func sectionsFromTheRecord() {
        let record = ["visible": ["c", "a1"], "hidden": ["w", "e"]]
        // Right after launch the cache can show the concealed items as Visible.
        let cache = ["visible": ["c", "a1", "e", "w", "n"], "hidden": [String]()]
        let sections = SwapSections.fromRecord(record, snapshot: cache) { item in
            record.first { $0.value.contains(item) }?.key ?? "visible"
        }
        #expect(sections.sectionMap == ["c": "visible", "a1": "visible", "w": "hidden", "e": "hidden", "n": "visible"])
        #expect(sections.order["hidden"] == ["w", "e"])
        #expect(sections.order["visible"] == ["c", "a1", "n"], "n, which the record doesn't list, goes next to its cached neighbour")
    }

    @Test("An item the cache names in another form of a recorded identifier is the record's item, not a second one")
    func identifierForms() throws {
        let recorded = "com.knollsoft.Rectangle:Item-0", cached = "com.knollsoft.Rectangle:_NS:80"
        try #require(MenuBarItemTag.canonicalPersistentIdentifier(cached) == MenuBarItemTag.canonicalPersistentIdentifier(recorded))
        let record = ["hidden": [recorded]]
        let sections = SwapSections.fromRecord(record, snapshot: ["visible": ["c", cached]]) { item in
            record.first { $0.value.contains(item) }?.key ?? "visible"
        }
        #expect(sections.sectionMap == ["c": "visible", recorded: "hidden"], "the cached form isn't listed again in Visible")
    }

    @Test("What the swap moves in, what confirms the swap back, and whether a commit shows in the sections")
    func readings() {
        var memory = memory
        #expect(SwapSections.arriving(memory) == ["h", "u"])
        memory.placesBefore = ["a": .inline]
        #expect(SwapSections.expectedBack(memory, sectionMap: before) == ["a": .inline])
        #expect(SwapSections.expectedBack(memory, sectionMap: swapped).isEmpty)
        #expect(SwapSections.unprotectedStillSwapped(memory, sectionMap: swapped))
        #expect(!SwapSections.unprotectedStillSwapped(memory, sectionMap: before))
        #expect(!SwapSections.unprotectedStillSwapped(memory, sectionMap: ["other": "visible"]))
        // A swap back that left u where the swap put it (the user's) changed only a, b and h.
        memory.movedByUser = ["u"]
        memory.tradedBack = ["a": "visible", "b": "visible", "h": "hidden"]
        #expect(SwapSections.tradedBackLanded(memory, sectionMap: ["a": "visible", "b": "visible", "h": "hidden", "u": "visible"]))
        #expect(!SwapSections.tradedBackLanded(memory, sectionMap: swapped))
        memory.tradedBack = [:]
        #expect(!SwapSections.tradedBackLanded(memory, sectionMap: swapped), "nothing it traded is listed: no evidence")
    }

    @Test("An item drawn on the other side of a neighbour from before has changed order; its untouched neighbours haven't")
    func reorderedItems() {
        let arriving: Set = ["w", "e", "u"]
        #expect(SwapSections.reordered(before: ["w", "e", "u"], now: ["w", "e", "u"], among: arriving).isEmpty)
        #expect(SwapSections.reordered(before: ["w", "e", "u"], now: ["e", "w", "u"], among: arriving) == ["w", "e"])
        #expect(SwapSections.reordered(before: ["w", "e", "u"], now: ["u", "w", "e"], among: arriving) == ["e", "u"])
        #expect(SwapSections.reordered(before: ["c", "w", "e"], now: ["w", "c", "e"], among: ["w", "e"]) == ["w"], "only arriving items count")
        // E, not drawn now, doesn't count: W and U are neighbours then, and they traded places.
        #expect(SwapSections.reordered(before: ["w", "e", "u"], now: ["u", "w"], among: arriving) == ["w", "u"])
        #expect(SwapSections.reordered(before: ["w", "e", "u"], now: ["w", "u"], among: arriving).isEmpty)
    }
}

@MainActor
@Suite("Swap memory", .serialized, .scratchDefaults)
struct SwapMemoryTests {
    @Test("It is kept in Defaults' store, one of another version reads as none, and update reads the saved one first")
    func store() {
        let memory = SwapMemory(sectionsBefore: ["a": "visible"], sectionsSwapped: ["a": "hidden"], orderBefore: [:])
        #expect(memory.phase == .swapping)
        memory.save()
        #expect(SwapMemory.load() == memory)
        SwapMemory.update { $0.movedByUser.insert("x") }
        SwapMemory.update { $0.phase = .swapped }
        #expect(SwapMemory.load()?.movedByUser == ["x"] && SwapMemory.load()?.phase == .swapped)
        var old = memory
        old.version = 5
        old.save()
        #expect(SwapMemory.load() == nil)
        SwapMemory.clear()
        SwapMemory.update { $0.phase = .swapped }
        #expect(Defaults.store.data(forKey: SwapMemory.defaultsKey) == nil, "Nothing is made by an update without a memory")
    }
}

/// The toggle, through SwapController.toggle, against a fake system that keeps a layout and draws Visible's items.
@MainActor
@Suite("Swap toggle", .serialized, .scratchDefaults)
struct SwapToggleTests {
    @MainActor
    final class FakeSystem {
        var events: [String] = []
        var shown: [String] = []
        let original = SwapLayout(
            sectionMap: ["c": "visible", "a3": "visible", "a2": "visible", "a1": "visible", "w": "hidden", "e": "hidden"],
            order: ["visible": ["c", "a3", "a2", "a1"], "hidden": ["w", "e"]]
        )
        lazy var layout = original
        /// When set, the layout is read from here instead (the section record and a cache), and onCommit hears each commit.
        var layoutSource: (() -> SwapLayout)?
        var onCommit: ((SwapLayout) -> Void)?
        var arrivingOrders: [Set<String>] = []
        var readable = true
        var layoutApplying = false
        var editPending = false
        /// What a pending explicit Layout apply moved, as prepare reports it.
        var pendingMoved: Set<String> = []
        var neverDrawn: Set<String> = []
        /// Items drawn in macOS's overflow rather than inline.
        var overflowed: Set<String> = []
        /// Items the item cache doesn't hold: no entry in a visibility read.
        var uncached: Set<String> = []
        /// Runs when the swap waits for a ⌘-drag's membership reading (a drop it finishes, say).
        var onSettle: (() -> Void)?
        var settles = 0
        var holdOrderRead = false
        var readingOrder = false
        var drawnFails = false
        /// Visible's drawn order, when set; else its order in the layout.
        var drawnVisible: [String]?
        var holdRead = false
        var reading = false
        var holdOrder = false
        var holdDrawn = false
        var drawing = false
        var landing = SwapLanding.done
        /// Zen Mode is on: a swap in may not commit (MB-REV-016).
        var zen = false

        func environment() -> SwapEnvironment {
            SwapEnvironment(
                zenAllowsSwapIn: { !self.zen },
                layout: { self.layoutSource?() ?? self.layout },
                canHide: { _ in true },
                layoutApplying: { self.layoutApplying },
                layoutEditPending: { self.editPending },
                barReadable: {
                    self.reading = true
                    while self.holdRead, !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(5))
                    }
                    return self.readable
                },
                drawn: { items in
                    self.drawing = true
                    while self.holdDrawn, !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(5))
                    }
                    guard self.readable, !self.drawnFails else { return nil }
                    var read: [String: SwapPlace] = [:]
                    for item in items where !self.uncached.contains(item) {
                        let drawn = self.layout.sectionMap[item] == "visible" && !self.neverDrawn.contains(item)
                        read[item] = !drawn ? .hidden : self.overflowed.contains(item) ? .overflow : .inline
                    }
                    return read
                },
                drawnOrder: {
                    self.readingOrder = true
                    while self.holdOrderRead, !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(5))
                    }
                    return self.readable ? self.drawnVisible ?? self.layout.order["visible"] ?? [] : nil
                },
                name: { $0.uppercased() },
                membershipSettled: {
                    self.settles += 1
                    self.onSettle?()
                    self.onSettle = nil
                },
                enterLane: {
                    self.events.append("lane")
                    return { self.events.append("leave") }
                },
                prepare: {
                    self.events.append("prepare")
                    defer { self.pendingMoved = [] }
                    return self.pendingMoved
                },
                commit: { layout in
                    self.layout = layout
                    self.onCommit?(layout)
                    self.events.append("commit")
                    return { work in Task { @MainActor in await work() } }
                },
                verifyCommitted: { SwapSections.matches(expected: $0, actual: self.layout) },
                applyArrivingOrder: { arriving in
                    self.events.append("order")
                    self.arrivingOrders.append(arriving)
                    while self.holdOrder, !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(5))
                    }
                    return Task.isCancelled ? SwapLanding(confirmed: false) : self.landing
                },
                show: { _, text in
                    self.shown.append(text)
                    self.events.append("show: \(text)")
                }
            )
        }

        /// The layout swapped, Visible ["w", "e"] and Hidden ["c", "a3", "a2", "a1"].
        static let swappedMap = ["c": "hidden", "a3": "hidden", "a2": "hidden", "a1": "hidden", "w": "visible", "e": "visible"]
        static let swappedOrder = ["visible": ["w", "e"], "hidden": ["c", "a3", "a2", "a1"]]

        func memory(_ phase: SwapMemory.Phase) -> SwapMemory {
            var memory = SwapMemory(sectionsBefore: original.sectionMap, sectionsSwapped: Self.swappedMap, orderBefore: original.order)
            memory.phase = phase
            if phase == .swappingBack { memory.tradedBack = original.sectionMap }
            return memory
        }
    }

    private func settle(_ controller: SwapController) async {
        for _ in 0 ..< 1600 where controller.isBusy {
            try? await Task.sleep(for: .milliseconds(5))
        }
        try? await Task.sleep(for: .milliseconds(20))
    }

    private func until(_ condition: () -> Bool) async {
        for _ in 0 ..< 600 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func swapped(_ system: FakeSystem) async -> SwapController {
        let controller = SwapController()
        // Every look at the bar still happens; only the real quarter second before each is cut.
        controller.confirmPause = .milliseconds(10)
        controller.toggle(system.environment())
        await settle(controller)
        return controller
    }

    @Test("Recorded Swap Back and the repair prelude keep own items and still return both sides of the trade", arguments: [false, true])
    func recordedBackChecksLiveGate(repair: Bool) async throws {
        let world = LayoutEditorWorld()
        let spacer = try LayoutEditorWorld.spacer()
        let proxy = LayoutEditorWorld.item(MenuBarItemTag(namespace: .thaw, title: GroupFolders.autosavePrefix + UUID().uuidString))
        let listedOnly = "\(ThawMenuBarIdentity.bundleIdentifier):Item-0"
        let own = [spacer.uniqueIdentifier, proxy.uniqueIdentifier, listedOnly]
        world.seat([spacer, proxy])
        let appState = world.appState
        let live = SwapEnvironment.live(appState: appState, manager: appState.menuBarManager)
        let system = FakeSystem()
        let a = "com.example.a:A", b = "com.example.b:B"
        let before = ["hidden": own + [a], "visible": [b]]
        let swapped = ["visible": own + [a], "hidden": [b]]
        system.layout = SwapLayout(sectionMap: MenuBarManager.sectionMap(for: swapped), order: swapped)
        var memory = SwapMemory(sectionsBefore: MenuBarManager.sectionMap(for: before), sectionsSwapped: system.layout.sectionMap, orderBefore: before)
        memory.phase = .swapped
        memory.save()
        var env = system.environment()
        env.canHide = live.canHide
        let controller = SwapController()
        controller.isSwapped = true
        if repair {
            await controller.tradeBackAndClear(env)
        } else {
            #expect(controller.toggle(env))
            await settle(controller)
        }
        #expect(system.layout.order["hidden"] == [a])
        #expect(Set(system.layout.order["visible"] ?? []) == Set(own + [b]))
        withExtendedLifetime(world) {}
    }

    // MARK: Rounds

    @Test("Three rounds: the swap writes only the arriving order; the swap back writes none and is confirmed by sight")
    func threeRounds() async {
        let system = FakeSystem()
        let controller = SwapController()
        for round in 1 ... 3 {
            controller.toggle(system.environment())
            await settle(controller)
            #expect(controller.isSwapped, "round \(round)")
            #expect(system.layout.sectionMap["a1"] == "hidden" && system.layout.sectionMap["w"] == "visible")
            #expect(system.arrivingOrders.last == ["w", "e"], "Only the items coming from Hidden are ordered")
            #expect(SwapMemory.load()?.phase == .swapped)
            #expect(SwapMemory.load()?.placesBefore == ["c": .inline, "a3": .inline, "a2": .inline, "a1": .inline])
            #expect(SwapMemory.load()?.landedOrder == ["w", "e"])
            let orders = system.arrivingOrders.count
            controller.toggle(system.environment())
            await settle(controller)
            #expect(!controller.isSwapped)
            #expect(system.arrivingOrders.count == orders, "The swap back writes no order")
            #expect(system.layout.sectionMap == system.original.sectionMap, "round \(round)")
            #expect(system.layout.order["visible"] == system.original.order["visible"], "round \(round)")
            #expect(SwapMemory.load() == nil)
            #expect(system.shown.last == "Swapped back")
        }
        #expect(system.events.count { $0 == "lane" } == 6 && system.events.count { $0 == "leave" } == 6, "every commit is in the lane")
    }

    @Test("A cache that shows Hidden's items as Visible doesn't empty Hidden: the swap reads the section record")
    func cacheDisagreesWithRecord() async {
        let system = FakeSystem()
        // The record holds E and W in Hidden; the cache, read right after launch, lists them in Visible.
        var record = system.original.order
        let cache = ["visible": ["c", "a3", "a2", "a1", "e", "w"], "hidden": [String]()]
        system.layoutSource = {
            let sections = SwapSections.fromRecord(record, snapshot: cache) { item in
                record.first { $0.value.contains(item) }?.key ?? "visible"
            }
            return SwapLayout(sectionMap: sections.sectionMap, order: sections.order)
        }
        system.onCommit = { record = $0.order }
        let controller = await swapped(system)
        #expect(system.arrivingOrders.last == ["w", "e"], "E and W come in")
        #expect(record["hidden"]?.sorted() == ["a1", "a2", "a3", "c"], "the Visible group goes out")
        controller.toggle(system.environment())
        await settle(controller)
        #expect(record["hidden"] == ["w", "e"], "E and W go back to Hidden")
        #expect(record["visible"] == ["c", "a3", "a2", "a1"])
    }

    // MARK: The user's moves

    @Test("An item the user moved or assigned while swapped keeps its section")
    func userMoveKept() async {
        let system = FakeSystem()
        let controller = await swapped(system)
        SwapController.noteMovedByUser(["a2"])
        controller.toggle(system.environment())
        await settle(controller)
        #expect(system.layout.sectionMap["a2"] == "hidden")
        #expect(system.layout.sectionMap["a1"] == "visible")
    }

    @Test("A Layout edit while swapped is the user's; the swap's own writes and automatic ones aren't")
    func layoutEdits() async {
        let system = FakeSystem()
        _ = await swapped(system)
        ExplicitLayoutEdit.$isActive.withValue(true) {
            EditScope.$moved.withValue(["e"]) { SwapController.noteWrittenByEdit() }
            SwapWriteScope.$active.withValue(true) {
                EditScope.$moved.withValue(["w"]) { SwapController.noteWrittenByEdit() }
            }
        }
        EditScope.$moved.withValue(["c"]) { SwapController.noteWrittenByEdit() }
        #expect(SwapMemory.load()?.movedByUser == ["e"])
    }

    @Test("An unnamed item dragged while swapped: its app's items stay where they are, the rest swap back, and it's said")
    func unnamedGrabKeepsItsApp() async {
        let system = FakeSystem()
        system.layout = SwapLayout(
            sectionMap: ["c": "visible", "com.stats:Item-0": "visible", "com.stats:Item-1": "visible", "w": "hidden"],
            order: ["visible": ["c", "com.stats:Item-0", "com.stats:Item-1"], "hidden": ["w"]]
        )
        let controller = await swapped(system)
        SwapController.noteDrag(grabbed: [(identifier: "com.stats:Item-1", appName: "Stats", isUnnamed: true)])
        controller.toggle(system.environment())
        await settle(controller)
        #expect(system.layout.sectionMap["c"] == "visible" && system.layout.sectionMap["w"] == "hidden")
        #expect(system.layout.sectionMap["com.stats:Item-0"] == "hidden" && system.layout.sectionMap["com.stats:Item-1"] == "hidden")
        #expect(system.shown.last == "Swapped back. Stats kept its items where they were: one was dragged while swapped, and Rebrab can’t tell which.")
        #expect(!controller.isSwapped && SwapMemory.load() == nil)
    }

    @Test("A grab the press couldn't name is read once, from where it was pressed, when exactly one drawn item spans it")
    func grabReadFromItsPlace() {
        func item(_ title: String, x: Double, width: Double = 24, onScreen: Bool = true) -> MenuBarItem {
            MenuBarItem(
                tag: MenuBarItemTag(namespace: .string("com.example.\(title.lowercased())"), title: title, instanceIndex: 0),
                windowID: CGWindowID(x) + 1, ownerPID: 100, sourcePID: 300,
                bounds: CGRect(x: x, y: 0, width: width, height: 24), title: title, isOnScreen: onScreen
            )
        }
        let items = [item("Hidden", x: 1000, onScreen: false), item("E", x: 1000), item("W", x: 1030)]
        // Pressed below the frame, where the press found nothing: its x still names E.
        #expect(MenuBarItemManager.grabbedItem(at: CGPoint(x: 1010, y: 40), in: items)?.title == "E")
        #expect(MenuBarItemManager.grabbedItem(at: CGPoint(x: 900, y: 5), in: items) == nil, "over no item it stays unread")
        let overlapping = items + [item("O", x: 1005, width: 40)]
        #expect(MenuBarItemManager.grabbedItem(at: CGPoint(x: 1010, y: 5), in: overlapping) == nil, "two frames span it: unread")
    }

    @Test("A recovered grab feeds the drop-side reader as a named one; an unrecoverable one leaves it unread")
    func recoveredGrabFeedsTheReader() {
        let manager = MenuBarItemManager()
        let e = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.e"), title: "E", instanceIndex: 0),
            windowID: 1001, ownerPID: 100, sourcePID: 300, bounds: CGRect(x: 1000, y: 0, width: 24, height: 24), title: "E", isOnScreen: true
        )
        manager.itemCache[.visible] = [e]
        manager.dragMembership.pressLocation = CGPoint(x: 1010, y: 40)
        manager.noteDragStarted(pressing: nil)
        #expect(manager.dragMembership.pressed == [e.tag] && manager.dragMembership.unreadGrabs == 0)
        manager.dragMembership.clear()
        manager.dragMembership.pressLocation = CGPoint(x: 900, y: 5)
        manager.noteDragStarted(pressing: nil)
        #expect(manager.dragMembership.pressed == nil && manager.dragMembership.unreadGrabs == 1)
        manager.dragMembership.clear()
    }

    @Test("A drop the membership reading hasn't finished when the swap back is pressed is read first, and kept")
    func recoveredDropThenImmediateSwapBack() async {
        let system = FakeSystem()
        let controller = await swapped(system)
        // W was dragged across into Hidden; its membership reading finishes only when the swap back waits for it.
        system.onSettle = {
            system.layout.sectionMap["w"] = "hidden"
            system.layout.order["visible"] = ["e"]
            system.layout.order["hidden"] = ["w", "c", "a3", "a2", "a1"]
            SwapController.noteDrag(grabbed: [(identifier: "w", appName: "W", isUnnamed: false)])
        }
        controller.toggle(system.environment())
        await settle(controller)
        #expect(system.settles > 0)
        #expect(system.layout.sectionMap["w"] == "hidden", "the drop stands")
        #expect(system.layout.sectionMap["e"] == "hidden" && system.layout.sectionMap["a1"] == "visible")
    }

    @Test("An unread grab while the landing's order read is suspended: no baseline, so every arriving item stays, and it's said")
    func unreadGrabBeforeTheBaseline() async {
        let system = FakeSystem()
        system.holdOrderRead = true
        let controller = SwapController()
        controller.toggle(system.environment())
        await until { system.readingOrder }
        SwapController.noteDrag(grabbed: nil)
        system.holdOrderRead = false
        await settle(controller)
        #expect(SwapMemory.load()?.landedOrder == nil, "the read after the grab is no baseline")
        controller.toggle(system.environment())
        await settle(controller)
        #expect(system.layout.sectionMap["w"] == "visible" && system.layout.sectionMap["e"] == "visible", "both arriving items stay")
        #expect(system.layout.sectionMap["a1"] == "visible", "the departing ones come back")
        #expect(system.shown.last == "Swapped back. E and W stayed where they are: an item dragged while swapped couldn’t be read before Rebrab saw the bar’s order.")
    }

    @Test("Reset Settings keeps the same items an unread grab may have moved")
    func unreadGrabThroughReset() async {
        let system = FakeSystem()
        let controller = await swapped(system)
        system.drawnVisible = ["e", "w"]
        SwapController.noteDrag(grabbed: nil)
        await controller.tradeBackAndClear(system.environment())
        #expect(system.layout.sectionMap["w"] == "visible" && system.layout.sectionMap["e"] == "visible", "W and E traded places: both stay")
        #expect(system.layout.sectionMap["a1"] == "visible" && SwapMemory.load() == nil)
    }

    @Test("After an unread grab, the swap back keeps the arriving items whose drawn order changed, and names them")
    func unreadGrabKeepsReorderedItems() async {
        let system = FakeSystem()
        system.layout = SwapLayout(
            sectionMap: ["c": "visible", "a1": "visible", "w": "hidden", "e": "hidden", "u": "hidden"],
            order: ["visible": ["c", "a1"], "hidden": ["w", "e", "u"]]
        )
        let controller = await swapped(system)
        #expect(SwapMemory.load()?.landedOrder == ["w", "e", "u"])
        // U was dragged to the left end, and the grab couldn't be read.
        system.drawnVisible = ["u", "w", "e"]
        SwapController.noteDrag(grabbed: nil)
        controller.toggle(system.environment())
        await settle(controller)
        #expect(system.layout.sectionMap["u"] == "visible" && system.layout.sectionMap["e"] == "visible", "U and E, whose order changed, stay")
        #expect(system.layout.sectionMap["w"] == "hidden", "W, whose order didn't, goes back")
        #expect(system.layout.sectionMap["c"] == "visible" && system.layout.sectionMap["a1"] == "visible")
        #expect(system.shown.last == "Swapped back. E and U stayed where they are: an item dragged while swapped couldn’t be read, and their order changed.")
        #expect(!controller.isSwapped && SwapMemory.load() == nil)
    }

    @Test("After an unread grab that changed no arriving item's order, the swap back trades everything back")
    func unreadGrabWithNoReorder() async {
        let system = FakeSystem()
        let controller = await swapped(system)
        SwapController.noteDrag(grabbed: nil)
        controller.toggle(system.environment())
        await settle(controller)
        #expect(system.layout.sectionMap == system.original.sectionMap)
        #expect(system.shown.last == "Swapped back")
    }

    @Test("Items dragged within a section while swapped keep their section and place, in both directions")
    func withinSectionDrags() async {
        let system = FakeSystem()
        let controller = await swapped(system)
        // Within Visible, an arriving item; within Hidden (in Layout), a departing one.
        system.layout.order["visible"] = ["e", "w"]
        system.layout.order["hidden"] = ["a1", "c", "a3", "a2"]
        SwapController.noteDrag(grabbed: [(identifier: "e", appName: "E", isUnnamed: false)])
        SwapController.noteMovedByUser(["a1"])
        controller.toggle(system.environment())
        await settle(controller)
        #expect(system.layout.sectionMap["e"] == "visible" && system.layout.sectionMap["a1"] == "hidden")
        #expect(system.layout.sectionMap["w"] == "hidden" && system.layout.sectionMap["c"] == "visible")
        #expect(system.layout.order["visible"] == ["e", "c", "a3", "a2"], "e keeps its place; the items that came back follow their neighbours")
        #expect(system.layout.order["hidden"]?.first == "a1")
    }

    // MARK: Pending Layout edits (round 5, 2)

    @Test("A swap waits for a Layout edit still applying, and refuses if it doesn't end, saving and committing nothing")
    func swapWaitsForALayoutEdit() async {
        let system = FakeSystem()
        system.editPending = true
        let controller = SwapController()
        controller.layoutEditWait = .milliseconds(150)
        controller.toggle(system.environment())
        await settle(controller)
        #expect(system.shown.last == SwapController.layoutEditText)
        #expect(!system.events.contains("commit") && !system.events.contains("prepare") && SwapMemory.load() == nil && !controller.isSwapped)
        // One that ends within the wait: the swap goes on, and what it moved isn't folded into the fresh memory.
        system.pendingMoved = ["e"]
        controller.layoutEditWait = .seconds(5)
        controller.toggle(system.environment())
        try? await Task.sleep(for: .milliseconds(60))
        #expect(!system.events.contains("commit"), "it waits")
        system.editPending = false
        await settle(controller)
        #expect(controller.isSwapped && system.layout.sectionMap["e"] == "visible")
        #expect(SwapMemory.load()?.movedByUser.isEmpty == true)
    }

    @Test("A swap back keeps what a Layout apply still pending moved: it's read before the trade is worked out")
    func swapBackKeepsAPendingEdit() async {
        let system = FakeSystem()
        let controller = await swapped(system)
        system.pendingMoved = ["a2"]
        controller.toggle(system.environment())
        await settle(controller)
        #expect(system.layout.sectionMap["a2"] == "hidden", "the pending edit's item keeps its place")
        #expect(system.layout.sectionMap["a1"] == "visible" && system.layout.sectionMap["w"] == "hidden")
        #expect(SwapMemory.load() == nil && !controller.isSwapped)
    }

    // MARK: Stops and clears

    @Test("A clear while the swap back reads the bar commits nothing, saves nothing and says nothing")
    func clearDuringRead() async {
        let system = FakeSystem()
        let controller = await swapped(system)
        system.holdRead = true
        let shown = system.shown.count, commits = system.events.count { $0 == "commit" }
        system.reading = false
        controller.toggle(system.environment())
        await until { system.reading }
        controller.clear()
        system.holdRead = false
        await settle(controller)
        #expect(system.events.count { $0 == "commit" } == commits)
        #expect(system.shown.count == shown)
        #expect(SwapMemory.load() == nil && !controller.isSwapped)
    }

    @Test("A clear while the swap reads the departing items' visibility: nothing is saved, prepared, committed or said")
    func clearDuringSwapInRead() async {
        let system = FakeSystem()
        system.holdDrawn = true
        let controller = SwapController()
        controller.toggle(system.environment())
        await until { system.drawing }
        controller.clear()
        system.holdDrawn = false
        await settle(controller)
        #expect(!system.events.contains("prepare") && !system.events.contains("commit"))
        #expect(system.shown.isEmpty)
        #expect(SwapMemory.load() == nil && !controller.isSwapped)
        #expect(system.events.count { $0 == "lane" } == system.events.count { $0 == "leave" }, "the lane is given back")
    }

    @Test("A clear while the swap's order write waits stops it, and nothing is saved or said after")
    func clearDuringLanding() async {
        let system = FakeSystem()
        system.holdOrder = true
        let controller = SwapController()
        controller.toggle(system.environment())
        await until { system.events.contains("order") }
        let shown = system.shown.count
        controller.clear()
        await settle(controller)
        #expect(system.shown.count == shown)
        #expect(SwapMemory.load() == nil && !controller.isSwapped)
    }

    @Test("A stop (a layout apply starting) ends work in flight and keeps the memory, which only a clear ends")
    func stopKeepsTheMemory() async {
        let system = FakeSystem()
        system.holdOrder = true
        let controller = SwapController()
        controller.toggle(system.environment())
        await until { system.events.contains("order") }
        controller.stop()
        await settle(controller)
        #expect(controller.isSwapped && SwapMemory.load()?.phase == .swapping, "the swap is as far as it got")
        controller.clear()
        #expect(!controller.isSwapped && SwapMemory.load() == nil)
    }

    // MARK: Quits and relaunches

    @Test("Each commit boundary a quit can fall on is reconciled at the next press from the sections")
    func commitBoundaries() async {
        let system = FakeSystem()
        // Before the swap's commit: nothing was traded, so the press swaps.
        system.memory(.swapping).save()
        Defaults.set(false, forKey: .swapActive)
        var controller = SwapController()
        controller.toggle(system.environment())
        await settle(controller)
        #expect(controller.isSwapped && system.layout.sectionMap["w"] == "visible")
        // After the swap's commit, before Swapped was saved: the press swaps back.
        controller.clear()
        system.layout = SwapLayout(sectionMap: FakeSystem.swappedMap, order: FakeSystem.swappedOrder)
        system.memory(.swapping).save()
        Defaults.set(false, forKey: .swapActive)
        controller = SwapController()
        controller.toggle(system.environment())
        await settle(controller)
        #expect(!controller.isSwapped && system.layout.sectionMap == system.original.sectionMap)
        // Before the swap back's commit: still swapped, so the press swaps back.
        system.layout = SwapLayout(sectionMap: FakeSystem.swappedMap, order: FakeSystem.swappedOrder)
        system.memory(.swappingBack).save()
        Defaults.set(true, forKey: .swapActive)
        controller = SwapController()
        controller.toggle(system.environment())
        await settle(controller)
        #expect(!controller.isSwapped && system.layout.sectionMap == system.original.sectionMap)
        // After the swap back's commit, before its memory went: not swapped, so the memory goes and the press swaps.
        system.memory(.swappingBack).save()
        Defaults.set(false, forKey: .swapActive)
        controller = SwapController()
        controller.toggle(system.environment())
        await settle(controller)
        #expect(controller.isSwapped && SwapMemory.load()?.phase == .swapped)
    }

    @Test("A swap back that left the user's item where the swap put it, then a quit: the relaunch doesn't read it as swapped")
    func protectedItemThenRelaunch() {
        let system = FakeSystem()
        // a2 was the user's while swapped: the swap back traded the rest and left a2 in Hidden.
        var memory = system.memory(.swappingBack)
        memory.movedByUser = ["a2"]
        memory.tradedBack = ["c": "visible", "a3": "visible", "a1": "visible", "w": "hidden", "e": "hidden"]
        memory.save()
        var after = system.original
        after.sectionMap["a2"] = "hidden"
        system.layout = after
        Defaults.set(false, forKey: .swapActive)
        let controller = SwapController()
        controller.reconcile(system.environment())
        #expect(!controller.isSwapped && SwapMemory.load() == nil, "the swap back's commit landed")
    }

    @Test("A quit after the swap's commit but before SwapActive was saved, then Reset Settings: the bar is traded back")
    func crashThenReset() async {
        let system = FakeSystem()
        system.layout = SwapLayout(sectionMap: FakeSystem.swappedMap, order: FakeSystem.swappedOrder)
        system.memory(.swapping).save()
        Defaults.set(false, forKey: .swapActive)
        let controller = SwapController()
        await controller.tradeBackAndClear(system.environment())
        #expect(system.layout.sectionMap == system.original.sectionMap)
        #expect(system.arrivingOrders.isEmpty)
        #expect(!controller.isSwapped && SwapMemory.load() == nil)
    }

    // MARK: What it says

    @Test("An arriving order the writer refuses names the items and why; the swap stays consistent and swaps back")
    func refusedArrivingOrder() async {
        let system = FakeSystem()
        system.landing = SwapLanding(confirmed: false, refused: ["W": "placing it would have moved other items"])
        let controller = await swapped(system)
        #expect(controller.isSwapped && SwapMemory.load()?.phase == .swapped)
        #expect(system.shown.last == "Swapped, but Rebrab couldn’t put W in order: placing it would have moved other items.")
        controller.toggle(system.environment())
        await settle(controller)
        #expect(!controller.isSwapped && system.shown.last == "Swapped back")
    }

    @Test("An arriving order the bar doesn't show, with no refusal, says so without pointing at Layout")
    func unconfirmedArrivingOrder() async {
        let system = FakeSystem()
        system.landing = SwapLanding(confirmed: false)
        let controller = await swapped(system)
        #expect(controller.isSwapped)
        #expect(system.shown.last == "Swapped, but the menu bar doesn’t show the new order yet.")
        #expect(system.shown.allSatisfy { !$0.contains("Layout says") })
    }

    @Test("A swap back waits for a Layout edit still applying, and refuses if it doesn't end, committing nothing")
    func swapBackWaitsForALayoutEdit() async {
        let system = FakeSystem()
        let controller = await swapped(system)
        let commits = system.events.count { $0 == "commit" }
        system.editPending = true
        controller.layoutEditWait = .milliseconds(150)
        controller.toggle(system.environment())
        await settle(controller)
        #expect(system.shown.last == SwapController.layoutEditText)
        #expect(system.events.count { $0 == "commit" } == commits && controller.isSwapped && SwapMemory.load()?.phase == .swapped)
        // One that ends within the wait: the swap back goes on.
        controller.layoutEditWait = .seconds(5)
        controller.toggle(system.environment())
        try? await Task.sleep(for: .milliseconds(60))
        #expect(system.events.count { $0 == "commit" } == commits, "it waits")
        system.editPending = false
        await settle(controller)
        #expect(!controller.isSwapped && system.layout.sectionMap == system.original.sectionMap)
    }

    @Test("An item that was inline must come back inline; one already in the overflow may come back there")
    func placeClassIsKept() async {
        let system = FakeSystem()
        system.overflowed = ["a3"]
        let controller = await swapped(system)
        #expect(SwapMemory.load()?.placesBefore["a3"] == .overflow)
        // After the swap back A3 is in the overflow again (fine) and A1, inline before, comes back behind it.
        system.overflowed = ["a3", "a1"]
        controller.toggle(system.environment())
        await settle(controller)
        #expect(system.shown.last == "Swapped back. A1 came back behind the menu bar’s overflow.")
        // With A1 inline again, nothing is said.
        system.overflowed = ["a3"]
        controller.toggle(system.environment())
        await settle(controller)
        controller.toggle(system.environment())
        await settle(controller)
        #expect(system.shown.last == "Swapped back")
    }

    @Test("A swap back whose every read fails says it couldn't check; one whose app quit says it isn't running")
    func confirmationMessages() async {
        let system = FakeSystem()
        var controller = await swapped(system)
        system.drawnFails = true
        controller.toggle(system.environment())
        await settle(controller)
        #expect(system.shown.last == "Swapped back. Rebrab couldn’t read the menu bar, so it couldn’t check that 4 items are shown again.")
        system.drawnFails = false
        controller = await swapped(system)
        system.uncached = ["a3"]
        controller.toggle(system.environment())
        await settle(controller)
        #expect(system.shown.last == "Swapped back. A3 isn’t running now.")
    }

    @Test("A departing item not drawn again is reported")
    func notShownReported() async {
        let system = FakeSystem()
        let controller = await swapped(system)
        system.neverDrawn = ["a3"]
        controller.toggle(system.environment())
        await settle(controller)
        #expect(system.shown.last == "Swapped back. 1 item isn’t shown yet.")
        #expect(SwapMemory.load() == nil && !controller.isSwapped)
    }

    @Test("A departing item the cache didn't hold has no baseline: the swap back says it couldn't check it")
    func uncachedItemUnconfirmable() async {
        let system = FakeSystem()
        system.uncached = ["a3"]
        let controller = await swapped(system)
        #expect(SwapMemory.load()?.unconfirmable == ["a3"] && SwapMemory.load()?.placesBefore == ["c": .inline, "a2": .inline, "a1": .inline])
        controller.toggle(system.environment())
        await settle(controller)
        #expect(system.layout.sectionMap == system.original.sectionMap)
        #expect(system.shown.last == "Swapped back. Rebrab couldn’t check where A3 is: it wasn’t running when you swapped.")
    }

    @Test("A swap whose visibility read fails is refused before anything is saved or committed")
    func failedBaselineRefuses() async {
        let system = FakeSystem()
        system.drawnFails = true
        let controller = SwapController()
        controller.toggle(system.environment())
        await settle(controller)
        #expect(system.shown.last == SwapController.unreadText)
        #expect(!system.events.contains("prepare") && !system.events.contains("commit"))
        #expect(SwapMemory.load() == nil && !controller.isSwapped)
    }

    // MARK: Refusals and order

    @Test("On a bar that can't be read, swapping back is refused and the memory kept")
    func hiddenBarRefuses() async {
        let system = FakeSystem()
        let controller = await swapped(system)
        system.readable = false
        controller.toggle(system.environment())
        await settle(controller)
        #expect(system.shown.last == SwapController.barHiddenText)
        #expect(controller.isSwapped && SwapMemory.load()?.phase == .swapped)
    }

    @Test("While a layout applies (a profile, a restore, Rebuild, a reset), a swap is refused and says so")
    func layoutApplyingRefuses() async {
        let system = FakeSystem()
        system.layoutApplying = true
        let controller = SwapController()
        #expect(!controller.toggle(system.environment()))
        #expect(!system.events.contains("commit"))
        #expect(system.shown.last == SwapController.layoutApplyingText)
    }

    @Test("A swap back while the swap lands stops it and trades back")
    func swapBackWhileLanding() async {
        let system = FakeSystem()
        system.holdOrder = true
        let controller = SwapController()
        controller.toggle(system.environment())
        await until { system.events.contains("order") }
        controller.toggle(system.environment())
        await settle(controller)
        #expect(!controller.isSwapped)
        #expect(system.layout.sectionMap == system.original.sectionMap)
        #expect(system.shown.last == "Swapped back")
    }

    @Test("A swap right after a swap back waits for it")
    func swapWaitsForSwapBack() async {
        let system = FakeSystem()
        let controller = await swapped(system)
        system.holdDrawn = true
        controller.toggle(system.environment())
        await until { system.events.count { $0 == "commit" } == 2 }
        controller.toggle(system.environment())
        try? await Task.sleep(for: .milliseconds(40))
        #expect(system.events.count { $0 == "commit" } == 2, "Nothing commits while the swap back confirms")
        system.holdDrawn = false
        await settle(controller)
        await until { controller.isSwapped }
        #expect(controller.isSwapped)
    }

    @Test("Zen starting while a swap reads the departing items: nothing is saved, prepared or committed, and it says so")
    func zenDuringSwapInRead() async {
        let system = FakeSystem()
        system.holdDrawn = true
        let controller = SwapController()
        controller.toggle(system.environment())
        await until { system.drawing }
        system.zen = true
        system.holdDrawn = false
        await settle(controller)
        #expect(!system.events.contains("prepare") && !system.events.contains("commit"))
        #expect(SwapMemory.load() == nil && !controller.isSwapped)
        #expect(system.shown == ["Zen Mode is on"])
        #expect(system.events.count { $0 == "lane" } == system.events.count { $0 == "leave" }, "the lane is given back")
    }

    @Test("A swap queued behind a swap back doesn't enter once Zen has started")
    func queuedSwapDuringZen() async {
        let system = FakeSystem()
        let controller = await swapped(system)
        system.holdDrawn = true
        controller.toggle(system.environment())
        await until { system.events.count { $0 == "commit" } == 2 }
        controller.toggle(system.environment())
        system.zen = true
        system.holdDrawn = false
        await settle(controller)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(system.events.count { $0 == "commit" } == 2, "The queued swap never committed")
        #expect(!controller.isSwapped && SwapMemory.load() == nil)
        #expect(system.shown.last == "Zen Mode is on")
    }

    @Test("Swapping back during Zen still runs: it shows nothing hidden")
    func swapBackDuringZen() async {
        let system = FakeSystem()
        let controller = await swapped(system)
        system.zen = true
        controller.toggle(system.environment())
        await settle(controller)
        #expect(!controller.isSwapped)
        #expect(system.layout.sectionMap == system.original.sectionMap)
        #expect(system.shown.last == "Swapped back")
    }

    @Test("Swapped with no record (an older version swapped): the two groups are traded back, with no order written")
    func noRecordTradesBack() async {
        Defaults.set(true, forKey: .swapActive)
        let system = FakeSystem()
        system.layout = SwapLayout(sectionMap: ["c": "hidden", "w": "visible"], order: ["visible": ["w"], "hidden": ["c"]])
        let controller = SwapController()
        controller.toggle(system.environment())
        await settle(controller)
        #expect(system.layout.sectionMap == ["c": "visible", "w": "hidden"])
        #expect(system.arrivingOrders.isEmpty)
        #expect(!controller.isSwapped && system.shown.last == SwapController.unverifiedBackText, "no baseline: it says to check")
    }

    @Test("A swap queued behind a swap back is dropped by a clear")
    func queuedToggleDroppedOnClear() async {
        let system = FakeSystem()
        let controller = await swapped(system)
        system.holdDrawn = true
        controller.toggle(system.environment())
        await until { system.events.count { $0 == "commit" } == 2 }
        controller.toggle(system.environment())
        controller.clear()
        system.holdDrawn = false
        await settle(controller)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(system.events.count { $0 == "commit" } == 2, "The queued swap never ran")
        #expect(!controller.isSwapped && SwapMemory.load() == nil)
    }

    @Test("Reset Settings trades a swapped bar back, with no order written, then clears the swap")
    func resetTradesBack() async {
        let system = FakeSystem()
        let controller = await swapped(system)
        let orders = system.arrivingOrders.count
        await controller.tradeBackAndClear(system.environment())
        #expect(system.layout.sectionMap == system.original.sectionMap)
        #expect(system.arrivingOrders.count == orders)
        #expect(!controller.isSwapped && SwapMemory.load() == nil)
    }
}

/// The landing's routing through the item manager (round 5 on #62, 3).
/// On a scratch store: its AppState writes Defaults (the failure ledger).
@MainActor
@Suite("Swap landing", .serialized, .scratchDefaults)
struct SwapLandingTests {
    @MainActor
    final class Seen {
        var explicit = false
        var moved: Set<String> = []
        var active = false
        var arriving: Set<String> = []
        var automaticActive: Bool?
    }

    @Test("The landing runs as an explicit edit moving only the arriving items, under the swap's scope, and names what was refused by item")
    func routing() async {
        let seen = Seen()
        let refused = await MenuBarItemManager.landSwapOrder(arriving: ["com.example.e:E", "com.example.w:W"], report: SwapLandingReport()) {
            seen.explicit = ExplicitLayoutEdit.isActive
            seen.moved = EditScope.moved
            seen.active = SwapWriteScope.active
            seen.arriving = SwapWriteScope.arriving
            // Automatic work started from the landing writes as any automatic pass does.
            await ExplicitLayoutEdit.automaticTask { seen.automaticActive = SwapWriteScope.active }.value
            SwapLandingReport.noteRefused("placing it would have moved other items", items: ["com.example.w:W"])
            return false
        }
        #expect(seen.explicit && seen.active)
        #expect(seen.moved == ["com.example.e:E", "com.example.w:W"] && seen.arriving == seen.moved)
        #expect(seen.automaticActive == false)
        #expect(refused == SwapLanding(confirmed: false, refused: ["com.example.w:W": "placing it would have moved other items"]))
        #expect(!SwapWriteScope.active && SwapLandingReport.current == nil, "nothing outlives the landing")
        let missed = await MenuBarItemManager.landSwapOrder(arriving: ["com.example.e:E"], report: SwapLandingReport()) { false }
        #expect(missed == SwapLanding(confirmed: false))
        let stopped = await MenuBarItemManager.landSwapOrder(arriving: ["com.example.e:E"], report: SwapLandingReport()) { nil }
        #expect(stopped == SwapLanding(confirmed: false))
        let done = await MenuBarItemManager.landSwapOrder(arriving: ["com.example.e:E"], report: SwapLandingReport()) {
            SwapLandingReport.noteRefused("temporary", items: ["com.example.e:E"])
            return true
        }
        #expect(done == .done, "a landing that confirms reports no refusal")
    }

    @Test("A user's order made since the landing began wins: a Layout apply pending or committed, or a ⌘-drag, in progress or ended")
    func userOrderedVisibleTable() {
        let start = ContinuousClock.now
        let before = start - .seconds(1), after = start + .seconds(1)
        #expect(!MenuBarItemManager.userOrderedVisible(explicitApplyPending: false, dragging: false, lastDragEnd: nil, since: start))
        #expect(MenuBarItemManager.userOrderedVisible(explicitApplyPending: true, dragging: false, lastDragEnd: nil, since: start))
        #expect(MenuBarItemManager.userOrderedVisible(explicitApplyPending: false, dragging: true, lastDragEnd: nil, since: start))
        #expect(MenuBarItemManager.userOrderedVisible(explicitApplyPending: false, dragging: false, lastDragEnd: after, since: start))
        #expect(!MenuBarItemManager.userOrderedVisible(explicitApplyPending: false, dragging: false, lastDragEnd: before, since: start))
        #expect(MenuBarItemManager.userOrderedVisible(explicitApplyPending: false, dragging: false, lastDragEnd: nil, lastLayoutEdit: after, since: start))
        #expect(!MenuBarItemManager.userOrderedVisible(explicitApplyPending: false, dragging: false, lastDragEnd: nil, lastLayoutEdit: before, since: start))
    }

    @Test("The landing yields after one attempt when a ⌘-drag ends, a Layout apply starts, or a Layout edit commits")
    func landingYields() async {
        let controller = RecordingSectionController(order: [.visible: ["com.example.w:W", "com.example.e:E"]])
        for user in ["drag", "slot", "commit"] {
            let manager = MenuBarItemManager()
            manager.savedSectionOrder = ["visible": ["com.example.w:W", "com.example.e:E"]]
            var attempts = 0
            let landing = await RulesController.$override.withValue(RulesController.Box(controller: controller)) {
                await manager.applySwapOrder(moving: ["com.example.w:W"]) { _, _ in
                    attempts += 1
                    switch user {
                    case "drag": manager.lastUserMenuBarDragEnd = .now
                    case "slot": manager.authoredVisibleOrderApply.start(explicit: true) { try? await Task.sleep(for: .seconds(2)) }
                    default:
                        // A real Layout commit between attempts: the user's order, which the landing must not replay over.
                        OverflowOrderPolicy.commitPaneOrder([], moved: [], previous: nil, section: .visible, controller: controller)
                    }
                    return false
                }
            }
            manager.authoredVisibleOrderApply.cancel()
            #expect(attempts == 1 && landing == .done, "\(user): one attempt, then the user's order stands")
        }
    }

    @Test("The writer's allowlist: any key outside a landing, only the arriving ones inside it")
    func allowlist() throws {
        #expect(SwapWriteScope.allows("status:com.example.x::X"))
        SwapWriteScope.$active.withValue(true) {
            SwapWriteScope.$keys.withValue(["status:com.example.e::E"]) {
                #expect(SwapWriteScope.allows("status:com.example.e::E"))
                #expect(!SwapWriteScope.allows("status:com.example.x::X"))
                #expect(!OrderWriteOrigin.mayWriteNow(ItemKey("status:com.example.x::X")), "planning counts it fixed")
                #expect(throws: SwapWriteScope.Refused.self) { try SwapWriteScope.check(["status:com.example.e::E", "status:com.example.x::X"]) }
            }
        }
    }
}

/// Swaps and the layout applies that reassign every item (round 5 on #62, 4).
@MainActor
@Suite("Swap and layout applies", .serialized, .scratchDefaults, .barReadable)
struct SwapLayoutApplyTests {
    @MainActor
    final class Box {
        var shown: [String] = []
        var pressed: Bool?
        var reads = 0
        var left = false
    }

    @Test("A swap pressed during a backup restore is refused; a restore refused in its lane leaves the swap and its memory")
    func restoreRefusesSwaps() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "SwapLayoutApplyTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let backup = LayoutBackups.backup(
            itemSectionMap: [:], itemOrder: ["hidden": ["com.example.a:A"]], pinnedHidden: [], pinnedAlwaysHidden: [],
            table: nil, reason: .beforeProfileApply, build: "test", now: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let url = try #require(try LayoutBackups.save(backup, in: folder))
        let appState = AppState()
        appState.menuBarManager.sectionController = RecordingSectionController()
        let box = Box()
        var env = SwapEnvironment.live(appState: appState, manager: appState.menuBarManager)
        env.show = { _, text in box.shown.append(text) }
        var memory = SwapMemory(sectionsBefore: ["com.example.a:A": "visible"], sectionsSwapped: ["com.example.a:A": "hidden"], orderBefore: [:])
        memory.phase = .swapped
        memory.save()
        appState.menuBarManager.swap.isSwapped = true
        // The bar reads at the request only, and the lane refuses the restore. Its before-restore backup is seeded, so it
        // reads no places: a capture that found nothing isn't admitted on a swapped bar, whose memory is a layout to lose.
        // The swap is pressed at the request; the lane's recheck (wringer 03#6) doesn't press it again.
        _ = try? await LayoutBackups.withTestPreimage {
            try await LayoutBackups.restore(url, appState: appState, folder: folder, preflight: {
                if box.pressed == nil { box.pressed = appState.menuBarManager.swap.toggle(env) }
            }) { _ in
                box.reads += 1
                return box.reads == 1 ? [:] : nil
            }
        }
        #expect(box.pressed == false)
        #expect(box.shown == [SwapController.layoutApplyingText])
        #expect(box.reads == 2, "the request and the lane each read the bar: the restore reached its lane")
        #expect(!LayoutBackups.isApplying)
        #expect(appState.menuBarManager.swap.isSwapped && SwapMemory.load() == memory, "the swap stands, its memory kept")
    }

    /// A swapped record, A (Visible before) in Hidden and W in Visible, with its memory saved and the swap on.
    private func swappedApp() -> (AppState, RecordingSectionController) {
        let appState = AppState()
        let a = "com.example.a:A", w = "com.example.w:W"
        let controller = RecordingSectionController(order: [.visible: [w], .hidden: [a]])
        controller.sectionAssignment = [w: .visible, a: .hidden]
        appState.menuBarManager.sectionController = controller
        var memory = SwapMemory(sectionsBefore: [a: "visible", w: "hidden"], sectionsSwapped: [a: "hidden", w: "visible"], orderBefore: ["visible": [a], "hidden": [w]])
        memory.phase = .swapped
        memory.save()
        appState.menuBarManager.swap.isSwapped = true
        return (appState, controller)
    }

    @Test("Rebuild Saved Layout on a swapped bar trades it back first, rather than making the swap the layout")
    func rebuildTradesBackFirst() async {
        let folder = FileManager.default.temporaryDirectory.appending(path: "SwapLayoutApplyTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (appState, controller) = swappedApp()
        _ = try? await LayoutBackups.withTestPreimage {
            try await LayoutBackups.rebuild(appState: appState, folder: folder, preflight: {}) { _ in [:] }
        }
        #expect(controller.sectionItemOrder[.visible]?.contains("com.example.a:A") == true, "A is back in Visible")
        #expect(controller.sectionItemOrder[.hidden]?.contains("com.example.w:W") == true, "W is back in Hidden")
        #expect(SwapMemory.load() == nil && !appState.menuBarManager.swap.isSwapped)
    }

    @Test("A real pending Layout apply reads as pending, and preparing reports what it moved and stops it")
    func realSlotPending() async {
        let appState = AppState()
        appState.menuBarManager.sectionController = RecordingSectionController()
        let env = SwapEnvironment.live(appState: appState, manager: appState.menuBarManager)
        let slot = appState.itemManager.authoredVisibleOrderApply
        EditScope.$moved.withValue(["com.example.a:A"]) {
            slot.start(explicit: true) { try? await Task.sleep(for: .seconds(5)) }
        }
        #expect(env.layoutEditPending())
        #expect(env.prepare() == ["com.example.a:A"])
        #expect(!slot.isPending && !env.layoutEditPending())
        // A concealed reorder's write still on its way counts as the Layout edit pending.
        MenuBarItemManager.concealedEditsPending += 1
        #expect(env.layoutEditPending())
        MenuBarItemManager.concealedEditsPending -= 1
        // So does a New Items placement between its commit and its move (MB-SEC-041), counted apart from other suites'.
        ArrivalPending.$pendingCount.withValue(.init()) {
            let token = ArrivalPlacement.beginPending()
            #expect(env.layoutEditPending())
            token.end()
            #expect(!env.layoutEditPending())
        }
    }

    @Test("A swap queued for the lane when a backup restore starts doesn't commit once it gets the lane")
    func queuedSwapDuringRestore() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "SwapLayoutApplyTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let backup = LayoutBackups.backup(
            itemSectionMap: [:], itemOrder: ["hidden": ["com.example.a:A"]], pinnedHidden: [], pinnedAlwaysHidden: [],
            table: nil, reason: .beforeProfileApply, build: "test", now: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let url = try #require(try LayoutBackups.save(backup, in: folder))
        let appState = AppState()
        let controller = RecordingSectionController(order: [.visible: ["com.example.a:A"], .hidden: ["com.example.w:W"]])
        appState.menuBarManager.sectionController = controller
        let box = Box()
        var env = SwapEnvironment.live(appState: appState, manager: appState.menuBarManager)
        env.show = { _, text in box.shown.append(text) }
        env.barReadable = { true }
        env.drawn = { items in Dictionary(uniqueKeysWithValues: items.map { ($0, SwapPlace.inline) }) }
        let repairs = appState.itemManager.repairs
        let hold = try #require(await repairs.enter(.profileLayoutApply, priority: .user))
        let swap = appState.menuBarManager.swap
        #expect(swap.toggle(env), "the swap starts, and waits for the lane")
        try? await Task.sleep(for: .milliseconds(50))
        // The hold is given back at the request; the lane's recheck (wringer 03#6) doesn't give it back again.
        _ = try? await LayoutBackups.withTestPreimage {
            try await LayoutBackups.restore(url, appState: appState, folder: folder, preflight: {
                if !box.left { box.left = true; repairs.leave(hold) }
            }) { _ in
                box.reads += 1
                return box.reads == 1 ? [:] : nil
            }
        }
        for _ in 0 ..< 200 where swap.isBusy {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(controller.commitScopes.isEmpty, "nothing committed")
        #expect(SwapMemory.load() == nil && !swap.isSwapped)
    }

    @Test("Reset Layout's commit waits for the lane a swap commits in")
    func resetWaitsForTheLane() async throws {
        let manager = MenuBarItemManager()
        let controller = RecordingSectionController(order: [.visible: ["a"], .hidden: ["b"]])
        let hold = try #require(await manager.repairs.enter(.profileLayoutApply, priority: .user))
        let reset = Task { await manager.resetControllerAssignmentInLane(to: [:], controller: controller) }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(controller.sectionItemOrder[.hidden] == ["b"], "the reset waits")
        manager.repairs.leave(hold)
        await reset.value
        #expect(controller.sectionItemOrder[.hidden] == nil, "then commits")
    }

    @Test("A swap pressed, or queued, while Restore Original Layout replays its journal is refused and commits nothing")
    func swapDuringJournalReplay() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "SwapLayoutApplyTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let control = MenuBarController(
            stateDirectory: directory, preferences: InMemoryPreferences([:]), home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), requiresGrants: false
        )
        let session = MenuBarControlSession(mechanism: MenuBarMechanism(testing: control))
        session.terminate = {}
        session.runningApplicationsForCoexistence = { [] }
        session.presentRestoreFailure = { _ in }
        let appState = AppState()
        let controller = RecordingSectionController(order: [.visible: ["com.example.a:A"], .hidden: ["com.example.w:W"]])
        appState.menuBarManager.sectionController = controller
        let box = Box()
        var env = SwapEnvironment.live(appState: appState, manager: appState.menuBarManager)
        env.show = { _, text in box.shown.append(text) }
        env.barReadable = { true }
        env.drawn = { items in Dictionary(uniqueKeysWithValues: items.map { ($0, SwapPlace.inline) }) }
        let repairs = appState.itemManager.repairs
        let hold = try #require(await repairs.enter(.profileLayoutApply, priority: .user))
        let swap = appState.menuBarManager.swap
        #expect(swap.toggle(env), "a swap queued for the lane")
        MenuBarControlSession.beforeJournalReplay = {
            box.pressed = SwapController().toggle(env)
            repairs.leave(hold)
            for _ in 0 ..< 100 where swap.isBusy {
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        defer { MenuBarControlSession.beforeJournalReplay = nil }
        await session.restoreAndQuit()
        #expect(box.pressed == false, "a fresh press is refused")
        #expect(controller.commitScopes.isEmpty && SwapMemory.load() == nil && !swap.isSwapped, "the queued one commits nothing")
        #expect(MenuBarControlSession.restoring == 0)
    }
}
