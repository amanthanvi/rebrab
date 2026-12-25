//
//  SettledEditTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// An explicit Layout edit pairs an app known by its place on the bar from a fresh walk, writes nothing when that
/// walk fails, and waits once, off the main thread, for an app whose order hasn't stood yet (council rounds 4, 5).
@MainActor
struct SettledEditTests {
    private final class FakeStore: SettledEdit.Store {
        /// The items whose pairing is by position.
        var positional: Set<String> = []
        var deadline: ContinuousClock.Instant?
        private(set) var retriesEnded = 0

        func needsFreshWalk(for items: [MenuBarItem]) -> Bool {
            items.contains { positional.contains($0.tag.title) }
        }

        func takeSettleDeadline() -> ContinuousClock.Instant? {
            defer { deadline = nil }
            return deadline
        }

        func endRetry() {
            retriesEnded += 1
        }
    }

    private static func item(_ title: String, x: CGFloat, onScreen: Bool = true) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.b"), title: title, instanceIndex: 0),
            windowID: CGWindowID(abs(x) + 1), ownerPID: 10, sourcePID: 10,
            bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: title, isOnScreen: onScreen
        )
    }

    /// Runs the edit as an explicit one, recording the lists it was given.
    private func run(
        _ store: FakeStore,
        paired: [MenuBarItem],
        cached: [MenuBarItem],
        explicit: Bool = true,
        walk: @escaping () async -> [MenuBarItem]?
    ) async -> (result: [String], seen: [[MenuBarItem]]) {
        var seen: [[MenuBarItem]] = []
        let body = {
            await SettledEdit.run(
                paired: paired, liveItems: cached, store: store, walk: walk, failed: ["failed"],
                merge: { $0 + $1 },
                edit: { items, _ in
                    seen.append(items)
                    return items.map { "\($0.tag.title)@\(Int($0.bounds.minX))" }
                }
            )
        }
        let result = explicit ? await ExplicitLayoutEdit.$isActive.withValue(true) { await body() } : await body()
        return (result, seen)
    }

    @Test("An Item-N edit walks the bar first and pairs from that walk, never the cached list")
    func itemNEditWalksFirst() async {
        let store = FakeStore()
        store.positional = ["B0"]
        let cached = [Self.item("B0", x: 1352)], walked = [Self.item("B0", x: 1376)]
        var walks = 0
        let (result, seen) = await run(store, paired: cached, cached: cached) {
            walks += 1
            return walked
        }
        #expect(walks == 1)
        #expect(seen == [walked])
        #expect(result == ["B0@1376"])
    }

    /// Council round 5, 1: an empty, failed or cancelled walk fell back to the cache.
    @Test("A walk that fails, comes back empty or is cancelled writes nothing")
    func failedWalksWriteNothing() async {
        let store = FakeStore()
        store.positional = ["B0", "B1"]
        let b0 = Self.item("B0", x: 1352), b1 = Self.item("B1", x: 1376)
        for walk: () async -> [MenuBarItem]? in [{ nil }, { [] }] {
            let (result, seen) = await run(store, paired: [b0, b1], cached: [b0, b1], walk: walk)
            #expect(result == ["failed"])
            #expect(seen.isEmpty)
        }
        // In a task of its own, with a store of its own: the cancelled walk cancels that task, not the test's, which
        // would skip the test.
        let cancelling = FakeStore()
        cancelling.positional = ["B0", "B1"]
        let task = Task { @MainActor in
            await run(cancelling, paired: [b0, b1], cached: [b0, b1]) {
                withUnsafeCurrentTask { $0?.cancel() }
                return [b0, b1]
            }
        }
        let (result, seen) = await task.value
        #expect(result == ["failed"])
        #expect(seen.isEmpty)
    }

    /// Settlement check on #30: a complete walk that doesn't list an item means it isn't drawn; the edit runs, and
    /// the store refuses that item as not drawn, rather than the whole edit (a profile switch's named items) aborting.
    @Test("An item a complete walk doesn't list stays in the edit's list, which still runs")
    func aMissingItemDoesNotAbortTheEdit() async {
        let store = FakeStore()
        store.positional = ["B0", "B1"]
        let b0 = Self.item("B0", x: 1352), b1 = Self.item("B1", x: 1376)
        let (result, seen) = await run(store, paired: [b0, b1], cached: [b0, b1]) { [Self.item("B1", x: 1380)] }
        #expect(seen.count == 1)
        #expect(result == ["B1@1380", "B0@1352"])
    }

    /// Settlement on #30, round 2: the store can't tell a walked item from a cached one, so the edit carries the walk.
    @Test("An edit on a walk runs with only the walk's items as drawn; an edit without a walk, with no walk at all")
    func theEditRunsWithWhatTheWalkListed() async {
        let store = FakeStore()
        store.positional = ["B0"]
        let cached = [Self.item("B0", x: 1352), Self.item("C", x: 1200)]
        let observe = { (items: [MenuBarItem], walked: Bool) -> [String] in
            guard WalkedScope.listed != nil else { return walked ? ["walked, no scope"] : ["no walk"] }
            return items.filter(WalkedScope.isUnlisted).map(\.tag.title)
        }
        let run = { (walk: [MenuBarItem]) in
            await ExplicitLayoutEdit.$isActive.withValue(true) {
                await SettledEdit.run(
                    paired: cached, liveItems: cached, store: store, walk: { walk }, failed: ["failed"], merge: { $0 + $1 }, edit: observe
                )
            }
        }
        #expect(await run([Self.item("B0", x: 1376)]) == ["C"], "the cached item the walk doesn't list is the one not drawn")
        store.positional = []
        #expect(await run([]) == ["no walk"])
    }

    @Test("The retry runs with its own walk's items as drawn, even when the first attempt didn't walk")
    func theRetryRunsWithItsOwnWalk() async {
        let store = FakeStore()
        store.deadline = .now + .milliseconds(20)
        let cached = [Self.item("W", x: 1328)]
        let result = await ExplicitLayoutEdit.$isActive.withValue(true) {
            await SettledEdit.run(
                paired: [], liveItems: cached, store: store, walk: { [Self.item("B0", x: 1352)] }, failed: ["failed"],
                merge: { $0 + $1 },
                edit: { items, _ in
                    guard WalkedScope.listed != nil else { return ["no walk"] }
                    return items.filter(WalkedScope.isUnlisted).map(\.tag.title)
                }
            )
        }
        #expect(result == ["no walk", "W"], "the retry's walk doesn't list the cached W")
    }

    @Test("An edit of named items, or an automatic pass, uses the list it was given and doesn't walk")
    func noWalkWithoutPositionalPairing() async {
        let store = FakeStore()
        let named = [Self.item("W", x: 1328)]
        var walks = 0
        let (result, _) = await run(store, paired: named, cached: named) {
            walks += 1
            return []
        }
        #expect(walks == 0 && result == ["W@1328"])
        store.positional = ["B0"]
        let b0 = [Self.item("B0", x: 1352)]
        let (automatic, _) = await run(store, paired: b0, cached: b0, explicit: false) {
            walks += 1
            return []
        }
        #expect(walks == 0 && automatic == ["B0@1352"], "automatic passes write only Rebrab's named keys")
    }

    @Test("Drift correction, an automatic pass that writes the user's keys, pairs from a fresh walk as an edit does")
    func driftCorrectionWalks() async {
        let store = FakeStore()
        store.positional = ["B0"]
        let cached = [Self.item("B0", x: 1352)], walked = [Self.item("B0", x: 1376)]
        var walks = 0
        let scope = DriftCorrectionScope.Scope(identifiers: ["com.example.a:A"], keys: ["status:com.example.a::A"])
        let (result, seen) = await DriftCorrectionScope.$current.withValue(scope) {
            await run(store, paired: cached, cached: cached, explicit: false) {
                walks += 1
                return walked
            }
        }
        #expect(walks == 1 && seen == [walked] && result == ["B0@1376"])
        scope.token.end()
        let (ended, _) = await DriftCorrectionScope.$current.withValue(scope) {
            await run(store, paired: cached, cached: cached, explicit: false) {
                walks += 1
                return walked
            }
        }
        #expect(walks == 1 && ended == ["B0@1352"], "a scope whose pass ended is no drift correction")
    }

    @Test("A settling target waits for the deadline, walks again and runs once more; both results count")
    func settlingWaitsOnceAndRetriesOnAFreshWalk() async {
        let store = FakeStore()
        store.deadline = .now + .milliseconds(80)
        let start = ContinuousClock.now
        var walks = 0
        let (result, seen) = await run(store, paired: [], cached: [Self.item("W", x: 1328)]) {
            walks += 1
            return [Self.item("B0", x: 1352)]
        }
        #expect(start.duration(to: .now) >= .milliseconds(80))
        #expect(walks == 1 && seen.count == 2)
        #expect(result == ["W@1328", "B0@1352", "W@1328"], "the retry's list is the walk plus the cached items it doesn't list")
        #expect(store.retriesEnded == 1)
    }

    /// Council round 5, 3: a cancelled sleep left the retry state behind for the next edit.
    @Test("A retry cancelled during its sleep still ends, and runs nothing more")
    func cancelledSleepEndsTheRetry() async {
        let store = FakeStore()
        // Far enough that no stall of a hosted process can pass it: a deadline already gone ends the sleep with no
        // cancel to see, and the retry runs (#321).
        store.deadline = .now + .seconds(3600)
        let task = Task { @MainActor in
            await run(store, paired: [], cached: [Self.item("W", x: 1328)]) { [Self.item("B0", x: 1352)] }
        }
        // The edit takes the deadline and goes straight into its sleep, with nothing between on the main actor, so
        // once the deadline is taken the task is asleep.
        var turns = 0
        while store.deadline != nil, turns < 3000 {
            turns += 1
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(store.deadline == nil, "the edit took its deadline and went to sleep")
        task.cancel()
        let (result, seen) = await task.value
        #expect(result == ["W@1328"] && seen.count == 1)
        #expect(store.retriesEnded == 1)
    }
}
