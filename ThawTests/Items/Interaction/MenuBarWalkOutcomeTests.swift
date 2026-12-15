//
//  MenuBarWalkOutcomeTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Synchronization
import Testing
@testable import Thaw

/// How many generations isolatedState() has handed out.
private enum IsolatedGenerations {
    static let used = Atomic<Int>(0)
}

/// What the walk does with a read cut short, an app it didn't ask, and a move's required apps.
extension MenuBarWalkConcurrencyTests {
    /// Apps besides the test host and the controls that the walk doesn't defer, so its rotation is theirs alone.
    static var foregroundPlainApps: [NSRunningApplication] {
        plainApps.filter { $0.activationPolicy != .prohibited }
    }

    /// A scan state whose passes no other test's late answers reach. The next walk merges a late answer when its owner
    /// was attempted in the answer's generation, and every fresh state's first pass is generation 1.
    static func isolatedState() -> MenuBarScanState<Provider.RawItem> {
        var state = MenuBarScanState<Provider.RawItem>()
        for _ in 0 ..< IsolatedGenerations.used.add(1000, ordering: .relaxed).newValue {
            _ = state.begin(owners: [], priorityOwners: [])
        }
        return state
    }

    @Test(
        "A read cut short at its budget is late: struck, not recorded, never merged, and its app keeps its items",
        .enabled(if: MenuBarWalkConcurrencyTests.itemOwner != nil, "needs an app besides the test host")
    )
    func cutShortReadIsLate() async throws {
        let app = try #require(Self.itemOwner)
        let owner = app.processIdentifier
        let first = Self.patientReader(apps: [app]) { _ in [Self.item(for: owner)] }
        let (_, state) = await Provider.enumerateMenuBarItemsResilient(state: Self.isolatedState(), scope: .discovery, priorityPIDs: [], reader: first)
        var cutShort = Self.patientReader(apps: [app]) { _ in [] }
        cutShort.read = { _, _, _, _, _ in ([Self.item(for: owner, x: 1300)], false, nil) }

        let snapshot = await Self.discovery(cutShort, state: state)

        #expect(!snapshot.freshItems.contains { $0.ownerPID == owner })
        #expect(snapshot.items.contains { $0.ownerPID == owner && $0.bounds.minX == 1200 }, "its items, with the geometry they had")
        #expect(!snapshot.items.contains { $0.bounds.minX == 1300 })
        #expect(Provider.slowResponders.withLock { $0.strikes(for: owner) } == 1)
        let late = [Self.item(for: owner)]
        #expect(Provider.lateAnswer(from: (late, false, nil), owner: owner, generation: 1)?.raw == nil, "a read cut short is never merged")
        #expect(Provider.lateAnswer(from: (late, true, nil), owner: owner, generation: 1)?.raw == late)
    }

    @Test(
        "An app not asked isn't struck or read; it keeps its items and its place in the rotation, and is excused",
        .enabled(if: MenuBarWalkConcurrencyTests.foregroundPlainApps.count >= 3, "needs three apps besides the test host")
    )
    func notAskedAppIsExcused() async throws {
        let apps = Array(Self.foregroundPlainApps.prefix(3))
        let pids = apps.map(\.processIdentifier)
        let asked = pids[0]
        let unasked = Array(pids.dropFirst())
        // A pass that read all three, in order.
        var state = Self.isolatedState()
        let pass = state.begin(owners: pids, priorityOwners: [])
        for (index, pid) in pass.owners.enumerated() {
            state.didAttempt(owner: pid, generation: pass.generation)
            state.record([Self.item(for: pid, x: 1000 + CGFloat(index) * 40)], owner: pid, generation: pass.generation)
        }
        // Their earlier reads haven't returned, so the walk doesn't ask them.
        let slots = Self.slots()
        var held: [Provider.WalkSlots.Lease] = []
        for pid in unasked {
            let lease = try #require(await slots.acquire(owner: pid, mayUseReserved: false, until: Self.farOff))
            held.append(lease)
        }
        let log = WalkReadLog()
        let reader = Self.patientReader(apps: apps, slots: slots) { app in
            log.enter(app.processIdentifier)
            log.leave()
            return [Self.item(for: app.processIdentifier, x: 1600)]
        }

        let (snapshot, after) = await Provider.enumerateMenuBarItemsResilient(state: state, scope: .discovery, priorityPIDs: [], reader: reader)
        held.forEach(slots.release)

        #expect(log.read == [asked])
        #expect(Provider.slowResponders.withLock { ledger in unasked.allSatisfy { ledger.decision(for: $0) == .probe } }, "not struck")
        #expect(unasked.allSatisfy { pid in snapshot.items.contains { $0.ownerPID == pid } }, "their items stay listed")
        #expect(!snapshot.freshItems.contains { unasked.contains($0.ownerPID) })
        #expect(snapshot.hasFreshMoveInventory, "excused from move geometry")
        #expect(snapshot.knownInventory.isSteady)
        #expect(!snapshot.knownInventory.isFresh, "with their items unread the pass is observation-only")
        #expect(!snapshot.completed)
        var next = after
        #expect(next.begin(owners: pids, priorityOwners: []).owners == unasked + [asked], "they keep their place in the rotation")
    }

    @Test(
        "A required app the walk didn't ask leaves the pass incomplete",
        .enabled(if: MenuBarWalkConcurrencyTests.plainApps.count >= 1, "needs an app besides the test host")
    )
    func requiredAppIsNeverExcused() async throws {
        let app = try #require(Self.plainApps.first)
        let pid = app.processIdentifier
        let (_, state) = await Provider.enumerateMenuBarItemsResilient(
            state: Self.isolatedState(), scope: .discovery, priorityPIDs: [], reader: Self.patientReader(apps: [app]) { _ in [Self.item(for: pid)] }
        )
        let slots = Self.slots()
        let held = try #require(await slots.acquire(owner: pid, mayUseReserved: false, until: Self.farOff))
        defer { slots.release(held) }
        let reader = Self.patientReader(apps: [app], slots: slots) { _ in [Self.item(for: pid)] }

        let (snapshot, _) = await Provider.enumerateMenuBarItemsResilient(
            state: state, scope: .requestedOwners, priorityPIDs: [pid], interactive: true, reader: reader
        )

        #expect(!snapshot.hasFreshMoveInventory)
        #expect(!snapshot.hasFreshOwnerInventory)
        #expect(snapshot.items.contains { $0.ownerPID == pid }, "its items stay listed")
        #expect(Provider.slowResponders.withLock { $0.decision(for: pid) } == .probe)
    }

    @Test(
        "A move's required app is read from a reserved slot while discovery holds every shared one",
        .enabled(if: MenuBarWalkConcurrencyTests.plainApps.count > MenuBarItemAXProvider.walkConcurrency, "needs nine apps besides the test host")
    )
    func priorityWalkTakesAReservedSlot() async throws {
        let apps = Array(Self.plainApps.prefix(Provider.walkConcurrency + 1))
        let moved = try #require(apps.last)
        let gate = WalkGate()
        defer { gate.open() }
        let slots = Self.slots()
        let timers = HandWalkTimers()
        let discovery = Self.gatedReader(apps: Array(apps.dropLast()), slots: slots, gate: gate, log: WalkReadLog(), timers: timers)
        let background = Task { await Self.discovery(discovery) }
        #expect(await walkEventually { slots.holders.count == Provider.walkConcurrency })
        let heldWhenRead = WalkBox(0)
        var move = Self.patientReader(apps: [moved], slots: slots) { app in
            heldWhenRead.set(slots.holders.count)
            return [Self.item(for: app.processIdentifier)]
        }
        move.timers = timers.timers

        let (snapshot, _) = await Provider.enumerateMenuBarItemsResilient(
            state: MenuBarScanState(), scope: .requestedOwners, priorityPIDs: [moved.processIdentifier], interactive: true, reader: move
        )
        gate.open()
        _ = await background.value

        #expect(heldWhenRead.value == Provider.walkConcurrency + 1, "read beside every shared slot's read")
        #expect(snapshot.freshItems.contains { $0.ownerPID == moved.processIdentifier })
        #expect(snapshot.hasFreshMoveInventory)
    }

    @Test(
        "A read whose thread doesn't start hands its slot back, and its app isn't asked",
        .enabled(if: MenuBarWalkConcurrencyTests.plainApps.count >= 2, "needs two apps besides the test host")
    )
    func threadThatFailsToStart() async {
        let apps = Array(Self.plainApps.prefix(2))
        let slots = Self.slots()
        let log = WalkReadLog()
        var reader = Self.patientReader(apps: apps, slots: slots) { app in
            log.enter(app.processIdentifier)
            return []
        }
        reader.startThread = { _, _ in false }

        let snapshot = await Self.discovery(reader)

        #expect(log.read.isEmpty)
        #expect(slots.isIdle, "no slot is left held")
        #expect(!snapshot.completed)
        #expect(Provider.slowResponders.withLock { ledger in apps.allSatisfy { ledger.decision(for: $0.processIdentifier) == .probe } })
    }

    @Test(
        "One reader's slots don't limit another's, and each test starts with the shared slots empty",
        .enabled(if: MenuBarWalkConcurrencyTests.plainApps.count >= 1, "needs an app besides the test host")
    )
    func slotsAreIsolated() async throws {
        #expect(Provider.walkSlots.isIdle)
        let app = try #require(Self.plainApps.first)
        let full = Self.slots(shared: 1, reserved: 0)
        let held = try #require(await full.acquire(owner: -1, mayUseReserved: false, until: Self.farOff))
        defer { full.release(held) }
        let log = WalkReadLog()

        _ = await Self.discovery(Self.patientReader(apps: [app]) { app in
            log.enter(app.processIdentifier)
            return []
        })

        #expect(log.read == [app.processIdentifier])
    }
}
