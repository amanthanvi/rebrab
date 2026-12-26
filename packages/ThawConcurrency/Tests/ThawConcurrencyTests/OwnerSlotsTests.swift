//
//  OwnerSlotsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Synchronization
import Testing
@testable import ThawConcurrency

/// Deadlines the test ends by hand, so no wait here depends on how fast the machine is. A wait's timer starts in a task of
/// its own, so it may get here after the test has let the deadlines pass, or after it was cancelled: it then returns at once.
private final class HandDeadlines: Sendable {
    private struct State {
        var havePassed = false
        var waiting: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    var sleep: @Sendable (ContinuousClock.Instant) async -> Void {
        { [self] _ in
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let isOver = state.withLock { state in
                        if !state.havePassed { state.waiting.append(continuation) }
                        return state.havePassed
                    }
                    if isOver { continuation.resume() }
                }
            } onCancel: {
                self.passAll()
            }
        }
    }

    /// Every deadline passes, those armed later included.
    func passAll() {
        let continuations = state.withLock { state in
            defer { state.waiting = [] }
            state.havePassed = true
            return state.waiting
        }
        for continuation in continuations {
            continuation.resume()
        }
    }
}

/// A deadline that passes after 30 s of real time, and says whether it did. A wait that should end sooner, at a
/// cancellation, can check that its deadline never passed instead of hanging on one that never comes.
private final class SafetyDeadline: Sendable {
    private let passed = Mutex(false)

    var hasPassed: Bool {
        passed.withLock { $0 }
    }

    var sleep: @Sendable (ContinuousClock.Instant) async -> Void {
        { [self] _ in
            guard (try? await Task.sleep(for: .seconds(30))) != nil else { return }
            passed.withLock { $0 = true }
        }
    }
}

/// Starts a wait and returns once it is in line, or records an issue when it never gets there.
private func waitInLine(
    _ slots: OwnerSlots<Int>, owner: Int, mayUseReserved: Bool = false, until deadline: ContinuousClock.Instant = .now + .seconds(3600),
    sourceLocation: SourceLocation = #_sourceLocation
) async -> Task<OwnerSlots<Int>.Lease?, Never> {
    let task = Task { await slots.acquire(owner: owner, mayUseReserved: mayUseReserved, until: deadline) }
    for _ in 0 ..< 10000 {
        if slots.waiting.contains(owner) { return task }
        await Task.yield()
    }
    Issue.record("Owner \(owner) never got in line", sourceLocation: sourceLocation)
    return task
}

@Suite("Owner slots")
struct OwnerSlotsTests {
    private let far = ContinuousClock.now + .seconds(3600)

    @Test("No more reads than the shared slots at once; a slot freed goes to the first in line")
    func limitAndOrder() async throws {
        let slots = OwnerSlots<Int>(shared: 2, parkedCap: 4)
        let one = try #require(await slots.acquire(owner: 1, mayUseReserved: false, until: far))
        _ = try #require(await slots.acquire(owner: 2, mayUseReserved: false, until: far))
        let three = await waitInLine(slots, owner: 3)
        let four = await waitInLine(slots, owner: 4)
        #expect(slots.holders == [1, 2])
        #expect(slots.waiting == [3, 4])

        slots.release(one)
        let granted = try #require(await three.value)
        #expect(granted.owner == 3)
        #expect(slots.holders == [2, 3])
        #expect(slots.waiting == [4])
        slots.reset()
        #expect(await four.value == nil)
    }

    @Test("One read per owner: an owner running, parked or in line gets no second slot, at once")
    func onePerOwner() async throws {
        let slots = OwnerSlots<Int>(shared: 1, parkedCap: 4)
        let lease = try #require(await slots.acquire(owner: 1, mayUseReserved: false, until: far))
        #expect(await slots.acquire(owner: 1, mayUseReserved: false, until: far) == nil, "running")
        let waiter = await waitInLine(slots, owner: 2)
        #expect(await slots.acquire(owner: 2, mayUseReserved: false, until: far) == nil, "in line")
        #expect(slots.writeOff(lease))
        #expect(try #require(await waiter.value).owner == 2)
        #expect(await slots.acquire(owner: 1, mayUseReserved: false, until: far) == nil, "parked")
        slots.release(lease)
        #expect(slots.parkedOwners.isEmpty)
    }

    @Test("A reserved slot goes only to a read that may use one, and before a shared one")
    func reservedSlots() async throws {
        let slots = OwnerSlots<Int>(shared: 1, reserved: 1, parkedCap: 4)
        let shared = try #require(await slots.acquire(owner: 1, mayUseReserved: false, until: far))
        #expect(!shared.isReserved)
        let plain = await waitInLine(slots, owner: 2)
        let required = try #require(await slots.acquire(owner: 3, mayUseReserved: true, until: far))
        #expect(required.isReserved, "the shared slot is taken, the reserved one isn't")
        #expect(slots.waiting == [2], "a read that may not use it still waits")

        slots.release(required)
        #expect(slots.waiting == [2], "a freed reserved slot doesn't go to it either")
        let first = try #require(await slots.acquire(owner: 4, mayUseReserved: true, until: far))
        #expect(first.isReserved, "a reserved slot first, while one is free")
        slots.release(shared)
        #expect(try #require(await plain.value).owner == 2)
    }

    @Test("A wait ends with no slot at its deadline, and an ask after the deadline gets none at once")
    func deadline() async {
        let deadlines = HandDeadlines()
        let slots = OwnerSlots<Int>(shared: 1, parkedCap: 4, sleep: deadlines.sleep)
        _ = await slots.acquire(owner: 1, mayUseReserved: false, until: far)
        let waiter = await waitInLine(slots, owner: 2)
        deadlines.passAll()
        #expect(await waiter.value == nil)
        #expect(slots.waiting.isEmpty)
        #expect(await slots.acquire(owner: 3, mayUseReserved: false, until: .now - .seconds(1)) == nil)
    }

    @Test("A cancelled wait ends at once with no slot; a lease already granted stays held")
    func cancellation() async throws {
        let deadline = SafetyDeadline()
        let slots = OwnerSlots<Int>(shared: 1, parkedCap: 4, sleep: deadline.sleep)
        let held = try #require(await slots.acquire(owner: 1, mayUseReserved: false, until: far))
        let waiter = await waitInLine(slots, owner: 2)
        waiter.cancel()
        #expect(await waiter.value == nil)
        #expect(!deadline.hasPassed, "the cancellation ended the wait, not its deadline")
        #expect(slots.waiting.isEmpty)
        #expect(slots.holders == [1], "cancelling a waiter doesn't free a slot")

        let granted = await waitInLine(slots, owner: 3)
        slots.release(held)
        let lease = try #require(await granted.value)
        granted.cancel()
        #expect(slots.holders == [3], "a cancel after the grant leaves the lease held, for its caller to hand back")
        slots.release(lease)
        #expect(slots.isIdle)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await slots.acquire(owner: 5, mayUseReserved: false, until: far)
        }
        #expect(await cancelled.value == nil, "an already cancelled task isn't given a slot")
    }

    @Test("A read written off frees its slot once and keeps its owner until it returns, up to the parked cap")
    func writeOff() async throws {
        let slots = OwnerSlots<Int>(shared: 1, parkedCap: 1)
        let first = try #require(await slots.acquire(owner: 1, mayUseReserved: false, until: far))
        #expect(slots.writeOff(first))
        #expect(!slots.writeOff(first), "once")
        #expect(slots.parkedOwners == [1])
        let second = try #require(await slots.acquire(owner: 2, mayUseReserved: false, until: far))
        #expect(!slots.writeOff(second), "at the cap the slot stays held")
        #expect(slots.holders == [2])
        slots.release(first)
        #expect(slots.parkedOwners.isEmpty)
        #expect(slots.writeOff(second), "below the cap again")
        slots.release(second)
        #expect(slots.isIdle)
    }

    @Test("A reset turns everyone in line away, and a lease from before it changes nothing")
    func resetIsolates() async throws {
        let slots = OwnerSlots<Int>(shared: 1, parkedCap: 4)
        let old = try #require(await slots.acquire(owner: 1, mayUseReserved: false, until: far))
        let waiter = await waitInLine(slots, owner: 2)
        slots.reset()
        #expect(await waiter.value == nil)
        #expect(slots.isIdle)
        let fresh = try #require(await slots.acquire(owner: 3, mayUseReserved: false, until: far))
        slots.release(old)
        #expect(slots.holders == [3], "the old lease's return frees nothing of the new table's")
        #expect(!slots.writeOff(old))
        slots.release(fresh)
    }
}
