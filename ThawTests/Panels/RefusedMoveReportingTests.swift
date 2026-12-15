//
//  RefusedMoveReportingTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056 with #461: a single-item move the controller refused writes nothing after it, no order and no concealed
/// order, whose token would supersede a queued edit's write, and isn't reported as moved: a Layout drop, a native bar
/// drop and Search's Move to. The queued writes run against a scratch store and the cached list, never the bar, and
/// nothing here shows a window.
@MainActor
@Suite("Refused moves report and write nothing", .serialized, .scratchDefaults, .timeLimit(.minutes(10)))
struct RefusedMoveReportingTests {
    private typealias World = FolderRestoreWorld

    /// An item in Hidden whose move out the controller refuses, as the reveal lock does, with a Hidden write already
    /// queued: the token a refused move must leave current.
    private func refusedWorld() throws -> (world: World, item: MenuBarItem, queued: UInt64) {
        let world = try World()
        let item = World.item("Mike", "M"), other = World.item("November", "N")
        world.run([item, other])
        world.place(.hidden, item, other)
        world.context.refusesMoves = true
        let manager = world.appState.itemManager
        // MenuBarAgent counted as honouring positions, so a write that is reached issues its token.
        manager.positionsDomainAccessCache = (true, .now + .seconds(3600))
        return (world, item, manager.concealedWriteState.issue(for: .hidden))
    }

    /// Runs body with Search's cache refresh stubbed and the concealed write's store and pairing seams: a queued write meets a scratch store.
    private func withSeams<Result>(_ body: () async -> Result) async -> Result {
        let store = PermittedPositionStore(wrapping: ConcealedOrderWriteWorld.Store([:]))
        let pairer: MenuBarItemManager.ConcealedOrderPairerSeam = { _, cached, _ in SettledEdit.PairingList(items: cached, listed: nil) }
        return await MenuBarSearchItemActions.$cacheRefreshOverride.withValue({}) {
            await MenuBarItemManager.$concealedWriteStoreForTesting.withValue(store) {
                await MenuBarItemManager.$concealedWritePairerForTesting.withValue(pairer) { await body() }
            }
        }
    }

    @Test("A Layout drop of one item the controller refused isn't recorded and writes no order or concealed order")
    func refusedLayoutDropWritesNothing() async throws {
        let (world, item, queued) = try refusedWorld()
        let before = world.controller.sectionItemOrder
        let drop = LayoutDropCommit.Drop(items: [item], source: .hidden, target: .visible, previousTargetOrder: [], targetOrder: [item])
        let landed = await withSeams { await LayoutDropCommit.perform(drop, appState: world.appState) }
        #expect(!landed)
        #expect(world.section(item) == .hidden)
        #expect(world.controller.sectionItemOrder == before)
        #expect(world.appState.itemManager.concealedWriteState.isCurrent(queued, for: .hidden), "the queued write still lands")
    }

    @Test("A bar drop of one item the controller refused writes no order or concealed order and registers no undo")
    func refusedBarDropWritesNothing() async throws {
        let (world, item, queued) = try refusedWorld()
        let before = world.controller.sectionItemOrder
        let landed = await withSeams {
            ExplicitLayoutEdit.perform {
                LayoutBarPaddingView.commitCrossSectionItemDrop(
                    item, members: [item], from: .hidden, to: .visible, orderedAs: [item],
                    controller: world.controller, appState: world.appState
                )
            }
        }
        #expect(!landed)
        #expect(world.controller.sectionItemOrder == before)
        #expect(world.appState.itemManager.concealedWriteState.isCurrent(queued, for: .hidden))
        #expect(!world.undoManager.canUndo)
    }

    @Test("A bar drop of an anchored system item the controller refused commits no order, schedules nothing and fails")
    func refusedAnchoredDropSchedulesNothing() async throws {
        let world = try World()
        let item = World.item("Papa", "P"), other = World.item("Quebec", "Q")
        world.run([item, other])
        world.place(.visible, item)
        world.place(.hidden, other)
        world.context.refusesMovesTo = [.hidden]
        let manager = world.appState.itemManager
        manager.positionsDomainAccessCache = (true, .now + .seconds(3600))
        let queued = manager.concealedWriteState.issue(for: .hidden)
        let before = world.controller.sectionItemOrder
        let landed = await withSeams {
            ExplicitLayoutEdit.perform {
                LayoutDropCommit.recordAnchoredDrop(
                    of: item, orderedAs: [other, item], from: .visible, to: .hidden,
                    controller: world.controller, appState: world.appState, previous: nil
                )
            }
        }
        #expect(!landed)
        #expect(world.section(item) == .visible)
        #expect(world.controller.sectionItemOrder == before)
        #expect(manager.concealedWriteState.isCurrent(queued, for: .hidden), "the queued write still lands")
        #expect(!world.undoManager.canUndo)
    }

    // Search's single move and the keyboard's are checked short of `perform`'s result capsule, which puts a panel on
    // screen whatever the outcome: the commit's own answer here, the keyboard's through a cancelled authorization.

    @Test("Search's Move to that the controller refused says it didn't commit and writes no order or concealed order")
    func refusedSearchMoveReportsNoSuccess() async throws {
        let (world, item, queued) = try refusedWorld()
        let before = world.controller.sectionItemOrder
        let committed = await withSeams {
            await MenuBarSearchItemActions.commitMove(item, groupMembers: nil, to: .visible, from: .hidden, appState: world.appState)
        }
        #expect(committed == false, "not reported as moved")
        #expect(world.section(item) == .hidden)
        #expect(world.controller.sectionItemOrder == before)
        #expect(!world.undoManager.canUndo)
        #expect(world.appState.itemManager.concealedWriteState.isCurrent(queued, for: .hidden))
    }

    @Test("A keyboard move that didn't land registers no undo step and isn't announced")
    func refusedKeyboardMoveRegistersNothing() async throws {
        let world = try World()
        let item = World.item("Oscar", "O")
        world.run([item])
        world.place(.hidden, item)
        try world.lock([.hidden], answering: [.dismissed])
        var announced = 0
        LayoutBarKeyboard.performSectionMove(
            tag: item.tag, from: .hidden, to: .visible, appState: world.appState, undoManager: world.undoManager,
            landed: { announced += 1 }
        )
        await world.settle { world.script.asked == 1 }
        await world.settle()
        #expect(world.script.asked == 1)
        #expect(world.section(item) == .hidden)
        #expect(announced == 0)
        #expect(!world.undoManager.canUndo)
    }

    @Test("Search's batch Move to that the controller refused lands nothing and records no undo")
    func refusedSearchBatchLandsNothing() async throws {
        let (world, item, _) = try refusedWorld()
        let landed = await withSeams { await MenuBarSearchItemActions.performMove([item], to: .visible, appState: world.appState, recordsUndo: true) }
        #expect(landed.isEmpty)
        #expect(world.section(item) == .hidden)
        #expect(!world.undoManager.canUndo)
    }
}
