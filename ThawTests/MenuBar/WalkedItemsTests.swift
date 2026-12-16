//
//  WalkedItemsTests.swift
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

/// Settlement on #30, round 2: after a walk, only the items it lists are drawn (WalkedScope). A cached item the walk
/// doesn't list keeps its old frame, which can sit on a sibling's drawn child; paired by position there, it would
/// take that sibling's key. These run the real store.
extension UnnamedItemOrderTests {
    /// B's two items swapped: Item-1 (B1) is now the left one, drawn at 1352, where the cache still has B0.
    static let afterTheSwap: [String: Double] = ["module:Clock": 0, item0: 200, item1: 224, "status:com.example.w::W": 248]

    /// What an edit after the swap pairs from: the walk lists W, B1 at 1352, B0's window under a new title (B9) at
    /// 1376 and the Clock, so cached B0, at 1352, is the one item it doesn't list.
    struct AfterTheSwap {
        let w: MenuBarItem, cachedB0: MenuBarItem, clock: MenuBarItem
        let walked: [MenuBarItem], live: [MenuBarItem]
    }

    func walkAfterTheSwap() -> AfterTheSwap {
        let (w, b0, b1, clock) = items()
        let movedB1 = MenuBarItem(
            tag: b1.tag, windowID: b1.windowID, ownerPID: b1.ownerPID, sourcePID: b1.sourcePID,
            bounds: CGRect(x: 1352, y: 0, width: 24, height: 24), title: b1.title, isOnScreen: true
        )
        let renamed = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.b"), title: "B9", instanceIndex: 0),
            windowID: b0.windowID, ownerPID: b0.ownerPID, sourcePID: Self.bPID,
            bounds: CGRect(x: 1376, y: 0, width: 24, height: 24), title: "B9", isOnScreen: true
        )
        let walked = [w, movedB1, renamed, clock]
        return AfterTheSwap(w: w, cachedB0: b0, clock: clock, walked: walked, live: SettledEdit.merged(cached: [w, b0, b1, clock], fresh: walked))
    }

    /// Runs body as an explicit edit on walked, as SettledEdit runs one, under a valid hold.
    func onTheWalk<T>(_ walked: [MenuBarItem], moved: [MenuBarItem] = [], _ body: () -> T) -> T {
        ExplicitLayoutEdit.perform {
            EditScope.$moved.withValue(Set(moved.map { MenuBarItemTag.canonicalPersistentIdentifier($0.uniqueIdentifier) })) {
                PositionWriteHold.$current.withValue(PositionWriteHold(label: "test") { true }) {
                    WalkedScope.$listed.withValue(WalkedScope.Listed(walked), operation: body)
                }
            }
        }
    }

    @Test("After a walk, a cached item it doesn't list, at its sibling's place, writes no key and refuses as not drawn")
    func anUnlistedItemIsNotPairedByItsCachedFrame() throws {
        let walk = walkAfterTheSwap()
        let order = [walk.cachedB0, walk.w, walk.clock].map(\.uniqueIdentifier)
        let edits: [(String, (MechanismPositionStore) -> Bool)] = [
            ("a move of B0", { $0.move(item: walk.cachedB0, to: .leftOfItem(walk.w), liveItems: walk.live, experimentalSystemItemHiding: false) }),
            ("a cluster [B0]", { $0.moveClusterAcrossDivider([walk.cachedB0], to: .leftOfItem(walk.w), liveItems: walk.live) }),
            ("a move whose destination is B0", {
                $0.move(item: walk.w, to: .rightOfItem(walk.cachedB0), liveItems: walk.live, experimentalSystemItemHiding: false)
            }),
            ("an order [B0, W, Clock]", { !$0.applyOrder(desiredOrder: order, liveItems: walk.live, experimentalSystemItemHiding: false).isEmpty }),
        ]
        for (edit, run) in edits {
            let (store, preferences, directory) = make(Self.afterTheSwap)
            defer { try? FileManager.default.removeItem(at: directory) }
            let refusals = Refusals()
            let wrote = onTheWalk(walk.walked, moved: [walk.cachedB0]) { run(store) }
            #expect(!wrote, "\(edit)")
            #expect(value(Self.item0, in: preferences) == 200 && value(Self.item1, in: preferences) == 224, "\(edit) wrote a B key")
            #expect(value("status:com.example.w::W", in: preferences) == 248, "\(edit)")
            // B still draws its items, so the cached one changed since the cache saw it.
            #expect(refusals.messages == [MechanismPositionStore.explanation(for: .renumbered)], "\(edit)")
        }
    }

    @Test("After a walk, a cached Item-N title it doesn't list isn't written by name when the app draws one item")
    func aStaleItemNTitleIsNotWritten() throws {
        let (store, preferences, directory) = make(Self.laidOut, bar: Bar(bDrawsOne: true))
        defer { try? FileManager.default.removeItem(at: directory) }
        let (w, _, _, clock) = items()
        let survivor = app("b", "Item-0", x: 1352, pid: Self.bPID), stale = app("b", "Item-1", x: 1376, pid: Self.bPID)
        let walked = [w, survivor, clock]
        let live = SettledEdit.merged(cached: [w, stale, clock], fresh: walked)
        let table = try #require(store.readTable())
        onTheWalk(walked) {
            #expect(store.resolve(stale, in: table, peers: live) == nil)
            #expect(store.resolve(survivor, in: table, peers: live) == ItemKey(Self.item0), "a listed title names its key under M1's rule")
        }
        let moved = onTheWalk(walked, moved: [stale]) {
            store.move(item: stale, to: .leftOfItem(w), liveItems: live, experimentalSystemItemHiding: false)
        }
        #expect(!moved)
        #expect(value(Self.item1, in: preferences) == 200)
        // Not in macOS's overflow either, at a location with two Item-N keys: no place key, so no anchor or barrier.
        onTheWalk(walked) { #expect(store.placeKey(of: stale, in: table, peers: live) == nil) }
    }

    @Test("After a walk, an item it doesn't list isn't on the bar in an order's plan, so it is no barrier and no member")
    func anUnlistedItemIsNoBarrier() throws {
        let (store, _, directory) = make(Self.afterTheSwap)
        defer { try? FileManager.default.removeItem(at: directory) }
        let walk = walkAfterTheSwap()
        let table = try #require(store.readTable())
        let (places, plan) = onTheWalk(walk.walked, moved: [walk.w]) {
            (
                store.barPlaces(among: walk.live, in: table, peers: walk.live),
                store.plannedKeys(of: [walk.cachedB0, walk.w, walk.clock], in: table, peers: walk.live)
            )
        }
        #expect(places[walk.cachedB0.uniqueIdentifier] == .hidden)
        #expect(!plan.hasUnknownMember)
        #expect(!plan.sequence.contains(nil))
        #expect(!plan.sequence.contains(ItemKey(Self.item1)), "B1's key isn't cached B0's place")
    }

    @Test("After a walk that doesn't list it, a retained concealed item with a named key is still written in its order")
    func aConcealedNamedItemIsStillWritten() throws {
        var table = Self.afterTheSwap
        table["status:com.example.c::C"] = 400
        let (store, preferences, directory) = make(table)
        defer { try? FileManager.default.removeItem(at: directory) }
        let walk = walkAfterTheSwap()
        // Its retained snapshot's frame, where it was last drawn; the walk doesn't list a concealed item.
        let concealed = app("c", "C", x: 1100, pid: Self.cPID)
        let written = onTheWalk(walk.walked, moved: [concealed]) {
            store.applyOrder(desiredOrder: [walk.w, concealed].map(\.uniqueIdentifier), liveItems: walk.live + [concealed], experimentalSystemItemHiding: false)
        }
        #expect(written.contains("status:com.example.c::C"))
        #expect(value(Self.item0, in: preferences) == 200 && value(Self.item1, in: preferences) == 224)
    }

    @Test("After a walk that doesn't list it, an overflowed named item still anchors an order")
    func anOverflowedNamedItemStillAnchors() throws {
        var table = Self.afterTheSwap
        table["status:com.example.o::O"] = 400
        let (store, _, directory) = make(table, bar: Bar(overflowsO: true))
        defer { try? FileManager.default.removeItem(at: directory) }
        let walk = walkAfterTheSwap()
        let overflowed = app("o", "O", x: 1200, pid: Self.oPID)
        let tableNow = try #require(store.readTable())
        let plan = onTheWalk(walk.walked, moved: [walk.w]) {
            store.plannedKeys(of: [overflowed, walk.w, walk.clock], in: tableNow, peers: walk.live + [overflowed])
        }
        let key = ItemKey("status:com.example.o::O")
        #expect(plan.fixed.contains(key))
        #expect(plan.sequence.contains(key))
    }

    // MARK: Item-N items a walk doesn't list, known by a name that can't be a sibling's (settlement round 3)

    /// O's keys with the bar of overflowsOItemN: Item-0 drawn at its value, Item-1 in macOS's overflow.
    static let withO: [String: Double] = afterTheSwap.merging(["status:com.example.o::Item-0": 476, "status:com.example.o::Item-1": 490]) { $1 }

    /// O's drawn Item-0, which the walk lists, and its overflowed Item-1, listed from the table and never walked.
    func oItems() -> (drawn: MenuBarItem, overflowed: MenuBarItem) {
        (app("o", "Item-0", x: 1100, pid: Self.oPID), app("o", "Item-1", x: 900, pid: Self.oPID))
    }

    @Test("After a walk, an overflowed Item-N item listed from the table still anchors an order")
    func anOverflowedItemNItemStillAnchors() throws {
        let (store, _, directory) = make(Self.withO, bar: Bar(overflowsOItemN: true))
        defer { try? FileManager.default.removeItem(at: directory) }
        let walk = walkAfterTheSwap(), (drawnO, overflowedO) = oItems()
        let walked = walk.walked + [drawnO]
        let table = try #require(store.readTable())
        let plan = onTheWalk(walked, moved: [walk.w]) {
            store.plannedKeys(of: [overflowedO, drawnO, walk.w, walk.clock], in: table, peers: walk.live + [drawnO, overflowedO])
        }
        // An Item-N key of an app with several is never written from its name, so it isn't among the keys the plan
        // orders or fixes; it anchors as a member and in the sequence, which a planned value mustn't pass.
        let key = ItemKey("status:com.example.o::Item-1")
        #expect(plan.sequence.contains(key))
        #expect(plan.members.contains(key))
        #expect(!plan.ordered.contains(key))
    }

    /// Fable's case on 203b31681: X at 246, the overflowed Item-1 at 262, Y moved leftmost; with the overflowed item
    /// out of the plan, the open-ended spread wrote Y to 266, past it into macOS's overflow (the base wrote 254).
    /// Here X is W (248), the overflowed item O's Item-1 (254), and Y B's paired Item-1 (224, drawn at 1352). On this
    /// fixture the planner lands Y between W and the next value in the table, the overflowed key's, even with that key
    /// out of the plan (251 with 203b31681's guards), so this pins the result rather than reproducing the spread; the
    /// plan's own keeping of the anchor is anOverflowedItemNItemStillAnchors.
    @Test("After a walk, an item moved leftmost isn't written past an overflowed Item-N item into the overflow")
    func aMovedItemStopsAtTheOverflowedAnchor() throws {
        var table = Self.withO
        table["status:com.example.o::Item-1"] = 254
        let (store, preferences, directory) = make(table, bar: Bar(overflowsOItemN: true))
        defer { try? FileManager.default.removeItem(at: directory) }
        let walk = walkAfterTheSwap(), (drawnO, overflowedO) = oItems()
        let movedB1 = try #require(walk.walked.first { $0.tag.title == "B1" })
        let order = [movedB1, overflowedO, walk.w, walk.clock].map(\.uniqueIdentifier)
        let written = onTheWalk(walk.walked + [drawnO], moved: [movedB1]) {
            store.applyOrder(desiredOrder: order, liveItems: walk.live + [drawnO, overflowedO], experimentalSystemItemHiding: false)
        }
        let y = try #require(value(Self.item1, in: preferences))
        #expect(written.contains(Self.item1), "Y is written")
        #expect(y > 248 && y < 254, "Y landed at \(y): left of W (248), and not past the overflowed Item-1 (254)")
        #expect(value("status:com.example.o::Item-1", in: preferences) == 254)
    }

    @Test("After a walk, a concealed single-item app known by its one Item-N key is still written in its order")
    func aConcealedOneKeyAppIsStillWritten() throws {
        var table = Self.afterTheSwap
        table["status:com.example.c::Item-0"] = 400
        let (store, preferences, directory) = make(table)
        defer { try? FileManager.default.removeItem(at: directory) }
        let walk = walkAfterTheSwap()
        let concealed = app("c", "Item-0", x: 1100, pid: Self.cPID)
        let written = onTheWalk(walk.walked, moved: [concealed]) {
            store.applyOrder(desiredOrder: [walk.w, concealed].map(\.uniqueIdentifier), liveItems: walk.live + [concealed], experimentalSystemItemHiding: false)
        }
        #expect(written.contains("status:com.example.c::Item-0"))
        #expect(value(Self.item0, in: preferences) == 200 && value(Self.item1, in: preferences) == 224)
    }
}
