//
//  SwapRecoveryStateTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// Swap-back state survives what it couldn't prove (wringer 01#3): an unreadable layout, corrupt or newer bytes,
/// partial evidence after a quit, and a commit the record doesn't hold all keep the memory and the Swapped flag.
@MainActor
@Suite("Swap recovery state", .serialized, .scratchDefaults)
struct SwapRecoveryStateTests {
    static let original = SwapLayout(
        sectionMap: ["a1": "visible", "a2": "visible", "h1": "hidden", "h2": "hidden"],
        order: ["visible": ["a1", "a2"], "hidden": ["h1", "h2"]]
    )
    static let swapped = SwapLayout(
        sectionMap: ["a1": "hidden", "a2": "hidden", "h1": "visible", "h2": "visible"],
        order: ["visible": ["h1", "h2"], "hidden": ["a1", "a2"]]
    )

    static func memory(_ phase: SwapMemory.Phase) -> SwapMemory {
        var memory = SwapMemory(sectionsBefore: original.sectionMap, sectionsSwapped: swapped.sectionMap, orderBefore: original.order)
        memory.phase = phase
        return memory
    }

    /// The sections, as a swap reads and commits them, and what each step did.
    @MainActor
    final class World {
        var layout: SwapLayout?
        /// What the record holds after a commit of this layout; the layout itself unless a test says otherwise.
        var saving: (SwapLayout) -> SwapLayout = { $0 }
        var committed: [SwapLayout] = []
        var prepares = 0
        var restoredPrepared = 0
        var lanes = 0
        var leaves = 0
        var laneOpen = true
        var shown: [String] = []

        init(_ layout: SwapLayout?) {
            self.layout = layout
        }

        func environment() -> SwapEnvironment {
            SwapEnvironment(
                layout: { self.layout },
                canHide: { _ in true },
                layoutApplying: { false },
                layoutEditPending: { false },
                barReadable: { true },
                drawn: { items in Dictionary(uniqueKeysWithValues: items.map { ($0, SwapPlace.inline) }) },
                drawnOrder: { self.layout?.order["visible"] },
                name: { $0 },
                membershipSettled: {},
                enterLane: {
                    self.lanes += 1
                    guard self.laneOpen else { return nil }
                    return { self.leaves += 1 }
                },
                prepare: {
                    self.prepares += 1
                    return []
                },
                restorePrepared: { _, _ in self.restoredPrepared += 1 },
                commit: { layout in
                    self.committed.append(layout)
                    self.layout = self.saving(layout)
                    return { work in Task { @MainActor in await work() } }
                },
                verifyCommitted: { SwapSections.matches(expected: $0, actual: self.layout ?? SwapLayout(sectionMap: [:], order: [:])) },
                applyArrivingOrder: { _ in .done },
                show: { _, text in self.shown.append(text) }
            )
        }
    }

    private func saveSwap(_ memory: SwapMemory?, flag: Bool) {
        if let memory { memory.save() } else { SwapMemory.clear() }
        Defaults.set(flag, forKey: .swapActive)
    }

    private func settle(_ controller: SwapController) async {
        for _ in 0 ..< 800 where controller.isBusy {
            try? await Task.sleep(for: .milliseconds(5))
        }
        try? await Task.sleep(for: .milliseconds(20))
    }

    private func savedBytes() -> Data? {
        Defaults.store.data(forKey: SwapMemory.defaultsKey)
    }

    // MARK: Unreadable layout

    @Test("A trade back on a layout that can't be read refuses before preparing, and keeps the memory and the Swapped flag")
    func unreadableBarRefusesTradeBackAndKeepsSwapMemory() async {
        let memory = Self.memory(.swapped)
        saveSwap(memory, flag: true)
        let world = World(nil)
        let controller = SwapController()
        let result = await controller.tradeBackAndClear(world.environment())
        #expect(result == .refused(SwapController.layoutUnreadReason))
        #expect(world.prepares == 0 && world.committed.isEmpty, "nothing is prepared or committed")
        #expect(controller.isSwapped && Defaults.bool(forKey: .swapActive))
        #expect(SwapMemory.load() == memory)
        // Swapped with no memory (an older version's swap): the flag stays until the groups can be traded and checked.
        saveSwap(nil, flag: true)
        let legacy = SwapController()
        #expect(await legacy.tradeBackAndClear(world.environment()) == .refused(SwapController.layoutUnreadReason))
        #expect(legacy.isSwapped && Defaults.bool(forKey: .swapActive) && world.committed.isEmpty)
    }

    // MARK: Corrupt, newer and older bytes

    @Test("Corrupt and newer-version swap bytes are kept as they are: no legacy trade, no clear, and a press says why")
    func corruptAndNewerSwapMemoryPreservedWithoutLegacyClear() async {
        let corrupt = Data("{not json".utf8)
        Defaults.store.set(corrupt, forKey: SwapMemory.defaultsKey)
        Defaults.set(true, forKey: .swapActive)
        #expect(SwapMemory.loadState() == .corrupt && SwapMemory.load() == nil)
        let world = World(Self.swapped)
        let reason = SwapController.unusableReason(.corrupt)
        #expect(await SwapController().tradeBackAndClear(world.environment()) == reason.map(SwapBackResult.refused))
        let pressed = SwapController()
        #expect(!pressed.toggle(world.environment()))
        #expect(world.shown.last == reason.map(SwapController.keptText))
        #expect(world.committed.isEmpty && world.prepares == 0, "no legacy trade of the two groups")
        #expect(savedBytes() == corrupt && Defaults.bool(forKey: .swapActive))

        let version = SwapMemory.currentVersion + 1
        let newer = Data(#"{"version": \#(version), "phase": "swapped"}"#.utf8)
        Defaults.store.set(newer, forKey: SwapMemory.defaultsKey)
        #expect(SwapMemory.loadState() == .newerVersion(version) && SwapMemory.load() == nil)
        let refused = await SwapController().tradeBackAndClear(world.environment())
        #expect(refused == SwapController.unusableReason(.newerVersion(version)).map(SwapBackResult.refused))
        #expect(world.committed.isEmpty && savedBytes() == newer && Defaults.bool(forKey: .swapActive))
    }

    @Test("An older version's swap memory is an upgrade's: the two groups are traded back as they are and the swap ends")
    func olderVersionMemoryTradesGroupsBackAsAnUpgrade() async throws {
        var memory = Self.memory(.swapped)
        memory.version = SwapMemory.currentVersion - 1
        try Defaults.store.set(JSONEncoder().encode(memory), forKey: SwapMemory.defaultsKey)
        Defaults.set(true, forKey: .swapActive)
        #expect(SwapMemory.loadState() == .olderVersion(SwapMemory.currentVersion - 1))
        let world = World(Self.swapped)
        let controller = SwapController()
        #expect(await controller.tradeBackAndClear(world.environment()) == .done)
        #expect(world.layout?.sectionMap == Self.original.sectionMap, "the groups are traded back")
        #expect(!controller.isSwapped && savedBytes() == nil)
    }

    // MARK: Membership and order

    @Test("Membership alone isn't proof: a read-back or a relaunch whose order differs keeps the swap; the full layout clears it")
    func reconcileAndVerifyRejectOrderMismatchAndAmbiguousSwappingBack() async {
        let expected = SwapSections.TradeBack(sectionMap: Self.original.sectionMap, order: Self.original.order)
        let wrongOrder = SwapLayout(sectionMap: Self.original.sectionMap, order: ["visible": ["a2", "a1"], "hidden": ["h1", "h2"]])
        #expect(!SwapSections.matches(expected: expected, actual: wrongOrder))
        #expect(SwapSections.matches(expected: expected, actual: Self.original))
        #expect(!SwapSections.matches(expected: expected, saved: nil), "no saved record holds a layout")
        #expect(SwapSections.matches(expected: SwapSections.TradeBack(sectionMap: [:], order: [:]), saved: nil))

        // The commit lands with the right membership and the wrong order: not proved, so kept.
        saveSwap(Self.memory(.swapped), flag: true)
        let world = World(Self.swapped)
        world.saving = { _ in wrongOrder }
        let controller = SwapController()
        #expect(await controller.tradeBackAndClear(world.environment()) == .refused(SwapController.unsavedReason))
        #expect(controller.isSwapped && SwapMemory.load()?.phase == .swapped, "Swapped again at once (R462 F1)")
        #expect(SwapMemory.load()?.tradedBackMap == Self.original.sectionMap && SwapMemory.load()?.tradedBackOrder == Self.original.order)

        // A quit between the commit and its check leaves the phase saved before the commit. A relaunch reads the same:
        // the saved layout's membership, not its order. Kept, and said at a press.
        SwapMemory.update { $0.phase = .swappingBack }
        let relaunched = SwapController()
        #expect(relaunched.reconcile(World(wrongOrder).environment()) == .refused(SwapController.unsettledReason))
        #expect(SwapMemory.load() != nil && relaunched.isSwapped)
        #expect(relaunched.reconcile(World(Self.original).environment()) == nil)
        #expect(SwapMemory.load() == nil && !relaunched.isSwapped, "the full layout is proof")
    }

    // MARK: A quit inside clear()

    @Test("A Swapped memory with the flag off, from a quit inside clear(): still swapped, it's traded back; superseded, it goes")
    func crashDuringClearLeavesSwappedMemoryWithFlagFalseAndReconciles() async {
        saveSwap(Self.memory(.swapped), flag: false)
        let world = World(Self.swapped)
        let recovered = SwapController()
        #expect(await recovered.tradeBackAndClear(world.environment()) == .done)
        #expect(world.layout?.sectionMap == Self.original.sectionMap)
        #expect(SwapMemory.load() == nil && !recovered.isSwapped)

        // A press swaps back, rather than swapping a swapped bar again over its memory.
        saveSwap(Self.memory(.swapped), flag: false)
        let pressedWorld = World(Self.swapped)
        let pressed = SwapController()
        #expect(pressed.toggle(pressedWorld.environment()))
        await settle(pressed)
        #expect(pressedWorld.layout?.sectionMap == Self.original.sectionMap && pressedWorld.committed.count == 1)
        #expect(SwapMemory.load() == nil && !pressed.isSwapped)

        // A layout that replaced the swap (here the user's a2 stayed in Hidden): nothing left to trade, so the memory goes.
        var memory = Self.memory(.swapped)
        memory.movedByUser = ["a2"]
        saveSwap(memory, flag: false)
        var replaced = Self.original
        replaced.sectionMap["a2"] = "hidden"
        replaced.order = ["visible": ["a1"], "hidden": ["h1", "h2", "a2"]]
        let replacedWorld = World(replaced)
        let superseded = SwapController()
        #expect(await superseded.tradeBackAndClear(replacedWorld.environment()) == .done)
        #expect(replacedWorld.committed.isEmpty && SwapMemory.load() == nil && !superseded.isSwapped)
    }

    // MARK: Partial evidence

    @Test("A swap a quit left half-shown, or a swap back the flag says didn't finish with nothing it traded listed, is kept")
    func partialEvidenceAfterAQuitIsKept() {
        let half = SwapLayout(
            sectionMap: ["a1": "hidden", "a2": "visible", "h1": "visible", "h2": "hidden"],
            order: ["visible": ["a2", "h1"], "hidden": ["h2", "a1"]]
        )
        let swapping = Self.memory(.swapping)
        saveSwap(swapping, flag: false)
        let controller = SwapController()
        #expect(controller.reconcile(World(half).environment()) == .refused(SwapController.unsettledReason))
        #expect(SwapMemory.load() == swapping && !controller.isSwapped)

        var swappingBack = Self.memory(.swappingBack)
        swappingBack.tradedBack = ["a1": "visible", "a2": "visible", "h1": "hidden", "h2": "hidden"]
        // The flag on: not proved (with it off, the flag is the proof: SwapRecoveryFlagTests).
        saveSwap(swappingBack, flag: true)
        let unlisted = SwapLayout(sectionMap: ["other": "visible"], order: ["visible": ["other"]])
        let flagged = SwapController()
        #expect(flagged.reconcile(World(unlisted).environment()) == .refused(SwapController.unsettledReason))
        #expect(SwapMemory.load() == swappingBack && flagged.isSwapped, "no evidence isn't evidence it landed")
    }

    @Test("A swap a quit left unlanded is settled though the user moved an item it would have: what they moved isn't judged")
    func unlandedSwapIgnoresWhatTheUserMoved() {
        // a2, which the swap would have hidden, the user put in Always Hidden; the rest is as before the swap.
        let unlanded = SwapLayout(
            sectionMap: ["a1": "visible", "a2": "alwaysHidden", "h1": "hidden", "h2": "hidden"],
            order: ["visible": ["a1"], "hidden": ["h1", "h2"], "alwaysHidden": ["a2"]]
        )
        var memory = Self.memory(.swapping)
        saveSwap(memory, flag: false)
        #expect(SwapController().reconcile(World(unlanded).environment()) == .refused(SwapController.unsettledReason))
        #expect(SwapMemory.load() == memory, "not the user's: a2 out of place is partial evidence")

        memory.movedByUser = ["a2"]
        saveSwap(memory, flag: false)
        let controller = SwapController()
        #expect(controller.reconcile(World(unlanded).environment()) == nil)
        #expect(SwapMemory.load() == nil && !controller.isSwapped, "the user's a2 is left out of both the sections and Visible's order")
    }

    // MARK: Swap Back's own commit

    @Test("A Swap Back whose commit the record doesn't hold keeps the swap; the next press trades back again")
    func unsavedSwapBackKeepsTheSwap() async {
        saveSwap(Self.memory(.swapped), flag: true)
        let world = World(Self.swapped)
        world.saving = { _ in Self.swapped }
        let controller = SwapController()
        #expect(controller.toggle(world.environment()))
        await settle(controller)
        #expect(controller.isSwapped && world.shown.last == SwapController.backUnsavedText)
        #expect(SwapMemory.load()?.phase == .swapped && SwapMemory.load()?.tradedBackMap == Self.original.sectionMap)
        #expect(SwapMemory.load()?.sectionsSwapped == Self.swapped.sectionMap, "the swap's own map, for the next press")
        #expect(world.restoredPrepared == 0, "it committed: the paused Layout apply isn't resumed over it")

        world.saving = { $0 }
        #expect(controller.toggle(world.environment()))
        await settle(controller)
        #expect(!controller.isSwapped && SwapMemory.load() == nil)
        #expect(world.layout?.sectionMap == Self.original.sectionMap && world.shown.last == SwapController.swappedBackText)
    }

    // MARK: The lane

    @Test("A trade back commits in the lane, refuses without it, and takes none when no swap is saved")
    func tradeBackTakesTheLane() async {
        let memory = Self.memory(.swapped)
        saveSwap(memory, flag: true)
        let world = World(Self.swapped)
        world.laneOpen = false
        #expect(await SwapController().tradeBackAndClear(world.environment()) == .refused(SwapController.laneReason))
        #expect(world.committed.isEmpty && world.prepares == 0 && SwapMemory.load() == memory)

        world.laneOpen = true
        #expect(await SwapController().tradeBackAndClear(world.environment()) == .done)
        #expect(world.lanes == 2 && world.leaves == 1 && world.committed.count == 1, "the lane is given back")

        saveSwap(nil, flag: false)
        #expect(await SwapController().tradeBackAndClear(world.environment()) == .done)
        #expect(world.lanes == 2, "nothing to trade: no lane")
    }
}
