//
//  SwapRecoveryFlagTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// What the Swapped flag proves after a quit (wringer 01#3, R462 B1 and S4). It goes off only once a swap back's record
/// read back as traded, or inside clear(), and on only once the swap's commit returned, so those memories are settled by
/// the flag, not by sections that have moved since.
@MainActor
@Suite("Swap recovery by the flag", .serialized, .scratchDefaults)
struct SwapRecoveryFlagTests {
    private typealias World = SwapRecoveryStateTests.World
    private static let original = SwapRecoveryStateTests.original
    private static let swapped = SwapRecoveryStateTests.swapped

    private func save(_ memory: SwapMemory, flag: Bool) {
        memory.save()
        Defaults.set(flag, forKey: .swapActive)
    }

    private func settle(_ controller: SwapController) async {
        for _ in 0 ..< 800 where controller.isBusy {
            try? await Task.sleep(for: .milliseconds(5))
        }
        try? await Task.sleep(for: .milliseconds(20))
    }

    /// What the swap held each time the confirmation read the bar.
    @MainActor
    private final class Seen {
        var reads: [(memory: Bool, flag: Bool)] = []
    }

    /// A swap back whose record read back as traded, with its whole layout saved.
    private static func provedSwapBack() -> SwapMemory {
        var memory = SwapRecoveryStateTests.memory(.swappingBack)
        memory.tradedBack = ["a1": "visible", "a2": "visible", "h1": "hidden", "h2": "hidden"]
        memory.tradedBackMap = original.sectionMap
        memory.tradedBackOrder = original.order
        return memory
    }

    @Test("A swap back with the flag off was proved: its memory goes, whatever the record shows since")
    func provedSwapBackIsSettledByTheFlag() async {
        // A quit came before the memory went, then the order mirrored and an item was placed.
        var moved = Self.original
        moved.sectionMap["n"] = "visible"
        moved.order = ["visible": ["a2", "a1", "n"], "hidden": ["h2", "h1"]]
        let memory = Self.provedSwapBack()
        save(memory, flag: false)
        let world = World(moved)
        let controller = SwapController()
        #expect(controller.reconcile(world.environment()) == nil)
        #expect(SwapMemory.load() == nil && !controller.isSwapped && !Defaults.bool(forKey: .swapActive))
        #expect(world.committed.isEmpty, "nothing is traded")

        // A recovery reads it the same way, with nothing to trade back.
        save(memory, flag: false)
        #expect(await SwapController().tradeBackAndClear(world.environment()) == .done)
        #expect(SwapMemory.load() == nil && world.committed.isEmpty)

        // One an older build saved without its layout goes the same way, as main cleared it.
        var older = memory
        older.tradedBackMap = nil
        older.tradedBackOrder = nil
        save(older, flag: false)
        #expect(SwapController().reconcile(world.environment()) == nil && SwapMemory.load() == nil)

        // Even on a layout that can't be read: the flag is the proof.
        save(memory, flag: false)
        #expect(SwapController().reconcile(World(nil).environment()) == nil && SwapMemory.load() == nil)
    }

    @Test("A swap back with the flag on isn't proved: it's checked again, and kept while it can't be settled")
    func unprovedSwapBackKeepsTheStrictCheck() {
        // Still swapped: traded back again.
        save(Self.provedSwapBack(), flag: true)
        let again = SwapController()
        #expect(again.reconcile(World(Self.swapped).environment()) == nil)
        #expect(again.isSwapped && SwapMemory.load()?.phase == .swapped)

        // Moved since, with nothing still swapped: kept and refused.
        var moved = Self.original
        moved.order = ["visible": ["a2", "a1"], "hidden": ["h2", "h1"]]
        save(Self.provedSwapBack(), flag: true)
        let kept = SwapController()
        #expect(kept.reconcile(World(moved).environment()) == .refused(SwapController.unsettledReason))
        #expect(kept.isSwapped && SwapMemory.load() == Self.provedSwapBack())
    }

    @Test("A swap with the flag on committed, so it's swapped; with the flag off, what the user moved since doesn't count")
    func swappingIsSettledByTheFlagAndLeavesOutTheUsersMoves() {
        // The user moved a1 back to Visible after the commit; a quit had stopped the arriving-order write.
        var memory = SwapRecoveryStateTests.memory(.swapping)
        memory.movedByUser = ["a1"]
        var moved = Self.swapped
        moved.sectionMap["a1"] = "visible"
        moved.order = ["visible": ["h1", "h2", "a1"], "hidden": ["a2"]]

        save(memory, flag: true)
        let flagged = SwapController()
        #expect(flagged.reconcile(World(nil).environment()) == nil, "the flag settles it without reading the sections")
        #expect(flagged.isSwapped && SwapMemory.load()?.phase == .swapped)

        // With the flag off (a quit before it was saved) the sections decide, leaving out the user's own move.
        save(memory, flag: false)
        let unflagged = SwapController()
        #expect(unflagged.reconcile(World(moved).environment()) == nil)
        #expect(unflagged.isSwapped && SwapMemory.load()?.phase == .swapped)
    }

    @Test("Swap Back's memory goes with the flag, before the confirmation: a quit during it leaves nothing to prove")
    func swapBackClearsItsMemoryWithTheFlag() async {
        var memory = SwapRecoveryStateTests.memory(.swapped)
        memory.placesBefore = ["a1": .inline]
        save(memory, flag: true)
        let world = World(Self.swapped)
        var env = world.environment()
        let seen = Seen()
        env.drawn = { items in
            seen.reads.append((SwapMemory.load() != nil, Defaults.bool(forKey: .swapActive)))
            return Dictionary(uniqueKeysWithValues: items.map { ($0, SwapPlace.inline) })
        }
        let controller = SwapController()
        #expect(controller.toggle(env))
        await settle(controller)
        #expect(!seen.reads.isEmpty, "the confirmation read the bar")
        #expect(seen.reads.allSatisfy { !$0.memory && !$0.flag }, "neither the memory nor the flag outlived the commit's proof")
        #expect(world.shown.last == SwapController.swappedBackText)
    }
}
