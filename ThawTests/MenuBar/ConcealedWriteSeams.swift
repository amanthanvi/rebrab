//
//  ConcealedWriteSeams.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
@testable import Thaw

/// Runs the concealed write's production entry points (writeConcealedOrderForManualEdit, a re-queue, a tokenless
/// writer's defaults) over ConcealedOrderWriteWorld through the Debug seams: the world's store and a pairing that lists
/// the cache, so no write reaches the live table or walks the live bar. A queued write's Task inherits the seams.
@MainActor
final class ConcealedWriteSeams {
    typealias World = ConcealedOrderWriteWorld

    let manager: MenuBarItemManager
    let controller: RebrabSectionController
    let store: World.Store
    let permitted: PermittedPositionStore
    /// Each queued write's result, in the order they finished.
    private(set) var results: [ConcealedWriteResult] = []
    /// How many walks ran.
    private(set) var walks = 0
    /// Run during a walk, by its number (1-based), once; a test changes the record there.
    var duringWalk: [Int: @MainActor () -> Void] = [:]
    /// Run and awaited during a walk, by its number, once, after duringWalk's: the writer stays inside its lane meanwhile.
    var duringWalkAwaiting: [Int: @MainActor () async -> Void] = [:]
    /// The pairing's answer; nil makes the walk fail.
    var pairs = true

    init(hidden: [MenuBarItem], visible: [MenuBarItem] = [], cachedHidden: [MenuBarItem]? = nil) {
        let world = World.make(hidden: hidden, visible: visible)
        manager = world.manager
        controller = world.controller
        store = world.store
        permitted = world.permitted
        trustPositions()
        if let cachedHidden {
            manager.itemCache[.hidden] = cachedHidden
            for item in cachedHidden where store.raw[store.key(for: item)] == nil {
                store.raw[store.key(for: item)] = 50
            }
        }
    }

    func key(_ item: MenuBarItem) -> String {
        store.key(for: item)
    }

    /// Keeps MenuBarAgent counted as honouring positions for an hour, past the access cache's 2 s life, which a
    /// test's waits outlast.
    func trustPositions() {
        manager.positionsDomainAccessCache = (true, .now + .seconds(3600))
    }

    /// Runs body as an explicit edit under the world's controller, with the seams in place. Not overriding: under the
    /// controller the manager's app state has installed, as in production.
    @discardableResult
    func run<Result>(overriding: Bool = true, _ body: () async -> Result) async -> Result {
        trustPositions()
        let pairer: MenuBarItemManager.ConcealedOrderPairerSeam = { [self] _, cached, _ in
            walks += 1
            let walk = walks
            duringWalk.removeValue(forKey: walk)?()
            if let awaiting = duringWalkAwaiting.removeValue(forKey: walk) { await awaiting() }
            return pairs ? SettledEdit.PairingList(items: cached, listed: nil) : nil
        }
        return await MenuBarItemManager.$concealedWriteStoreForTesting.withValue(permitted) {
            await MenuBarItemManager.$concealedWritePairerForTesting.withValue(pairer) {
                await MenuBarItemManager.$concealedWriteResultForTesting.withValue({ [self] _, result in results.append(result) }) {
                    await RulesController.$override.withValue(overriding ? RulesController.Box(controller: controller) : nil) {
                        await ExplicitLayoutEdit.$isActive.withValue(true) { await body() }
                    }
                }
            }
        }
    }

    /// Waits, at most two seconds, until count queued writes have finished, then a little longer for any that shouldn't.
    func settle(results count: Int) async {
        var waited = 0
        while results.count < count, waited < 200 {
            try? await Task.sleep(for: .milliseconds(10))
            waited += 1
        }
        for _ in 0 ..< 10 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(50))
    }

    /// Puts items in the table in that order (highest value first) at values no respace writes, as the person's last
    /// write left Hidden.
    func layTable(_ items: [MenuBarItem]) {
        for (index, item) in items.enumerated() {
            store.raw[key(item)] = Double(200 - index * 10)
        }
    }

    /// The section's current recorded order.
    var hiddenRecord: [String] {
        controller.sectionItemOrder[.hidden] ?? []
    }

    /// Whether the table orders items as listed, highest value first (the fake store's respace).
    func tableOrders(_ items: [MenuBarItem]) -> Bool {
        let values = items.compactMap { store.raw[key($0)] }
        return values.count == items.count && zip(values, values.dropFirst()).allSatisfy { $0 > $1 }
    }
}

/// Holds a section's lane from another task until the test opens it, so a writer that prepares meanwhile waits in line.
@MainActor
final class ConcealedLaneHold {
    private let gate = AsyncGate()
    private(set) var entered = false
    private var task: Task<Void, Never>?

    func take(_ repairs: RepairOrchestrator) async {
        start(repairs)
        await untilEntered()
    }

    /// Asks for the lane and returns at once. Without the caller's lane hold: from inside a write's lane, a child task
    /// would inherit that write's hold (RepairLane.ambient) and run in it rather than queue behind it.
    func start(_ repairs: RepairOrchestrator) {
        RepairLane.$ambient.withValue(nil) {
            task = Task { @MainActor [gate] in
                _ = await repairs.writeNow(.manualLayoutEdit, cause: .userEdit) { _ in
                    self.entered = true
                    await gate.wait()
                    return 0
                }
            }
        }
    }

    /// Waits, a bounded number of looks, until the hold has the lane.
    func untilEntered() async {
        var looks = 0
        while !entered, looks < 200 {
            await Task.yield()
            looks += 1
        }
    }

    func release() async {
        gate.open()
        await task?.value
    }
}

extension ConcealedWriteSeams {
    /// Lets a writer task started just before run to its first wait (the lane).
    static func letStartedTaskWait() async {
        for _ in 0 ..< 50 { await Task.yield() }
    }
}
