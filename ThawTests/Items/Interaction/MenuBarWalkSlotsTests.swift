//
//  MenuBarWalkSlotsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// How the walk's reads take slots: held until a read returns, given up at the walk's deadline, and written off after
/// their lease. Every read that blocks waits at a gate with a safety timeout, and every check is about what happened and
/// in what order, never about how long it took.
extension MenuBarWalkConcurrencyTests {
    /// Apps besides the test host and the controls, so none is a required owner.
    static var plainApps: [NSRunningApplication] {
        otherApps.filter {
            $0.bundleIdentifier != SharedConstants.menuBarHostingBundleID && $0.bundleIdentifier != Bundle.main.bundleIdentifier
        }
    }

    /// A reader whose reads all wait at gate, logged.
    static func gatedReader(
        apps: [NSRunningApplication],
        slots: Provider.WalkSlots,
        gate: WalkGate,
        log: WalkReadLog,
        timers: HandWalkTimers? = nil
    ) -> Provider.WalkReader {
        var reader = patientReader(apps: apps, slots: slots) { app in
            log.enter(app.processIdentifier)
            gate.wait()
            log.leave(app.processIdentifier)
            return []
        }
        if let timers { reader.timers = timers.timers }
        return reader
    }

    static func discovery(_ reader: Provider.WalkReader, state: MenuBarScanState<Provider.RawItem> = MenuBarScanState()) async -> Provider.InventorySnapshot {
        await Provider.enumerateMenuBarItemsResilient(state: state, scope: .discovery, priorityPIDs: [], reader: reader).snapshot
    }

    static let farOff = ContinuousClock.now + .seconds(3600)

    @Test(
        "A read the walk gave up on never starts, even once a slot frees, and its app isn't struck",
        .enabled(if: MenuBarWalkConcurrencyTests.plainApps.count >= 12, "needs a dozen apps besides the test host")
    )
    func givenUpReadNeverStarts() async {
        let apps = Array(Self.plainApps.prefix(12))
        let gate = WalkGate()
        defer { gate.open() }
        let log = WalkReadLog()
        let slots = Self.slots()
        var reader = Self.gatedReader(apps: apps, slots: slots, gate: gate, log: log)
        // The budget runs out long before the walk's deadline, both long before the gate's safety timeout, and no lease
        // runs out meanwhile.
        reader.perAppBudget = .milliseconds(50)
        reader.minimumBudget = .seconds(2)
        reader.leaseBeyondBudget = .seconds(600)

        let snapshot = await Self.discovery(reader)
        let readByTheWalk = log.read
        gate.open()
        #expect(await walkEventually { slots.isIdle })

        #expect(readByTheWalk.count <= Provider.walkConcurrency)
        #expect(log.read == readByTheWalk, "no read started after the walk gave up on it")
        #expect(!snapshot.completed)
        let unread = apps.map(\.processIdentifier).filter { !log.read.contains($0) }
        #expect(!unread.isEmpty)
        #expect(Provider.slowResponders.withLock { ledger in unread.allSatisfy { ledger.decision(for: $0) == .probe } })
    }

    @Test(
        "Reads that run past their budget keep their slots, so no more than the limit run at once",
        .enabled(if: MenuBarWalkConcurrencyTests.plainApps.count >= 12, "needs a dozen apps besides the test host")
    )
    func slowReadsKeepTheLimit() async {
        let gate = WalkGate()
        defer { gate.open() }
        let log = WalkReadLog()
        let slots = Self.slots()
        var reader = Self.gatedReader(apps: Array(Self.plainApps.prefix(12)), slots: slots, gate: gate, log: log)
        reader.perAppBudget = .milliseconds(50)
        reader.minimumBudget = .seconds(2)
        reader.leaseBeyondBudget = .seconds(600)

        _ = await Self.discovery(reader)
        gate.open()
        #expect(await walkEventually { slots.isIdle })

        #expect(log.peak <= Provider.walkConcurrency)
        #expect(log.peak > 1)
    }

    @Test(
        "A slow app is struck at its budget while the walk returns every other app's items",
        .enabled(if: MenuBarWalkConcurrencyTests.slowOwner != nil, "needs two apps besides the test host")
    )
    func slowAppDoesNotStarveTheOthers() async throws {
        let owner = try #require(Self.itemOwner).processIdentifier
        let slow = try #require(Self.slowOwner).processIdentifier
        let gate = WalkGate()
        defer { gate.open() }
        let log = WalkReadLog()
        let timers = HandWalkTimers()
        var reader = Self.patientReader(apps: Self.sampledApps) { app in
            log.enter(app.processIdentifier)
            if app.processIdentifier == slow { gate.wait() }
            log.leave(app.processIdentifier)
            return app.processIdentifier == owner ? [Self.item(for: owner)] : []
        }
        reader.timers = timers.timers

        let walk = Task { await Self.discovery(reader) }
        #expect(await walkEventually { timers.armed(.budget).contains(slow) })
        timers.fire(.budget, owner: slow)
        let snapshot = await walk.value
        let slowHadReturned = log.hasReturned(slow)
        gate.open()

        #expect(!slowHadReturned, "the walk returned while the slow read still ran")
        #expect(snapshot.items.contains { $0.ownerPID == owner })
        #expect(!snapshot.completed)
        #expect(Provider.slowResponders.withLock { $0.strikes(for: slow) } == 1)
    }

    @Test(
        "The budget starts when the read does, so a read that waited for a slot and then answered isn't struck",
        .enabled(if: MenuBarWalkConcurrencyTests.itemOwner != nil, "needs an app besides the test host")
    )
    func budgetStartsWhenTheReadStarts() async throws {
        let app = try #require(Self.itemOwner)
        let owner = app.processIdentifier
        let slots = Self.slots(shared: 1, reserved: 0)
        let blocker = try #require(await slots.acquire(owner: -1, mayUseReserved: false, until: Self.farOff))
        let timers = HandWalkTimers()
        var reader = Self.patientReader(apps: [app], slots: slots) { _ in [Self.item(for: owner)] }
        reader.timers = timers.timers

        let walk = Task { await Self.discovery(reader) }
        #expect(await walkEventually { slots.waiting == [owner] })
        // Time passes while it waits: every budget armed so far runs out.
        timers.fire(.budget)
        slots.release(blocker)
        let snapshot = await walk.value

        #expect(snapshot.freshItems.contains { $0.ownerPID == owner })
        #expect(Provider.slowResponders.withLock { $0.strikes(for: owner) } == 0)
    }

    @Test(
        "Two walks at once share the slots, so no more than the limit read at once, each app once",
        .enabled(if: MenuBarWalkConcurrencyTests.plainApps.count >= 12, "needs a dozen apps besides the test host")
    )
    func twoWalksShareTheSlots() async {
        let apps = Array(Self.plainApps.prefix(12))
        let gate = WalkGate()
        defer { gate.open() }
        let log = WalkReadLog()
        let slots = Self.slots()
        let timers = HandWalkTimers()
        let first = Self.gatedReader(apps: Array(apps.prefix(6)), slots: slots, gate: gate, log: log, timers: timers)
        let second = Self.gatedReader(apps: Array(apps.suffix(6)), slots: slots, gate: gate, log: log, timers: timers)

        async let firstWalk = Self.discovery(first)
        async let secondWalk = Self.discovery(second)
        #expect(await walkEventually {
            slots.holders.count == Provider.walkConcurrency && slots.waiting.count == 4 && log.current == Provider.walkConcurrency
        })
        gate.open()
        _ = await (firstWalk, secondWalk)

        #expect(log.peak <= Provider.walkConcurrency)
        #expect(log.read.count == apps.count)
        #expect(Set(log.read).count == apps.count)
    }

    @Test(
        "A read that outlives its lease gives its slot up once and keeps its app out until it returns, up to the cap",
        .enabled(if: MenuBarWalkConcurrencyTests.plainApps.count >= 2, "needs two apps besides the test host")
    )
    func leaseWritesOffAParkedRead() async throws {
        let apps = Array(Self.plainApps.prefix(2))
        let (first, second) = (apps[0].processIdentifier, apps[1].processIdentifier)
        let gate = WalkGate()
        defer { gate.open() }
        let log = WalkReadLog()
        let slots = Self.slots(shared: 1, reserved: 0, parkedCap: 1)
        let timers = HandWalkTimers()

        let walk = Task { await Self.discovery(Self.gatedReader(apps: [apps[0]], slots: slots, gate: gate, log: log, timers: timers)) }
        #expect(await walkEventually { timers.armed(.budget).contains(first) })
        timers.fire(.budget, owner: first)
        _ = await walk.value
        #expect(timers.fire(.lease, owner: first) == 1)
        #expect(slots.parkedOwners == [first])
        #expect(slots.holders.isEmpty, "its slot is free for the next read")
        #expect(Provider.slowResponders.withLock { $0.decision(for: first) } == .skipInFlight)

        let next = Task { await Self.discovery(Self.gatedReader(apps: apps, slots: slots, gate: gate, log: log, timers: timers)) }
        #expect(await walkEventually { timers.armed(.budget).contains(second) })
        timers.fire(.budget, owner: second)
        _ = await next.value
        #expect(log.read == [first, second], "the next walk read the other app and left the parked one out")
        timers.fire(.lease, owner: second)
        #expect(slots.holders == [second], "at the cap a lease isn't written off")
        #expect(slots.parkedOwners == [first])

        gate.open()
        #expect(await walkEventually { slots.isIdle })
        #expect(await walkEventually { Provider.slowResponders.withLock { $0.decision(for: first) } != .skipInFlight })
    }

    @Test(
        "Cancelling a walk ends its waits for a slot at once, and a read that started keeps its slot",
        .enabled(if: MenuBarWalkConcurrencyTests.plainApps.count >= 2, "needs two apps besides the test host")
    )
    func cancelledWaitEndsAtOnce() async throws {
        let gate = WalkGate()
        defer { gate.open() }
        let log = WalkReadLog()
        let slots = Self.slots(shared: 1, reserved: 0)
        let reader = Self.gatedReader(apps: Array(Self.plainApps.prefix(2)), slots: slots, gate: gate, log: log, timers: HandWalkTimers())

        let walk = Task { await Self.discovery(reader) }
        #expect(await walkEventually { slots.holders.count == 1 && slots.waiting.count == 1 })
        let reading = try #require(slots.holders.first)
        walk.cancel()
        let snapshot = await walk.value
        let readHadReturned = log.hasReturned(reading)

        #expect(!readHadReturned, "the walk returned without waiting for the read")
        #expect(slots.holders == [reading], "the read that started keeps its slot")
        #expect(slots.waiting.isEmpty)
        #expect(!snapshot.completed)
        #expect(Provider.slowResponders.withLock { $0.strikes(for: reading) } == 0, "a cancelled read isn't struck")
        gate.open()
        #expect(await walkEventually { slots.isIdle })
        #expect(log.read == [reading], "the wait that was cancelled never read")
    }
}
