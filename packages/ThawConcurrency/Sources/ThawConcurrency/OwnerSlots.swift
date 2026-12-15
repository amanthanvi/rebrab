//
//  OwnerSlots.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Synchronization

/// Slots for blocking reads, shared by every caller in the process: at most `shared` reads at once, plus `reserved` more
/// for callers that may use them, and one per owner.
///
/// A slot is held until its read returns, not until its caller stops waiting for the read, so a read the caller gave up
/// on still counts. A read that outlives its lease can be written off (``writeOff(_:)``): its slot frees, and the read
/// is parked, its owner still held, until it returns. At most `parkedCap` are parked; past that a lease isn't written
/// off and the slot stays held.
///
/// Waiting never blocks a thread. A wait ends with a lease, at its deadline, or when its task is cancelled, whichever
/// comes first, and each waiter is waiting, granted or abandoned under one lock, so a grant and a give-up can't both
/// win. A lease granted to a caller that then finds itself cancelled must be handed back with ``release(_:)``.
public final class OwnerSlots<Owner: Hashable & Sendable>: Sendable {
    /// A held slot, or a parked read. Hand it back with ``release(_:)`` when the read returns.
    public struct Lease: Hashable, Sendable {
        public let owner: Owner
        /// Whether it took one of the reserved slots.
        public let isReserved: Bool
        fileprivate let id: UInt64
        /// The table's epoch when it was granted; a lease from before a ``reset()`` changes nothing.
        fileprivate let epoch: UInt64
    }

    /// One caller waiting for a slot.
    fileprivate struct Waiter {
        let id: UInt64
        let owner: Owner
        let mayUseReserved: Bool
        /// Nil until the caller has registered its continuation.
        var continuation: CheckedContinuation<Lease?, Never>?
    }

    /// A waiter's fate when it was decided before the caller registered.
    fileprivate enum Early {
        case granted(Lease)
        case abandoned
    }

    fileprivate struct Table {
        var epoch: UInt64 = 0
        var nextID: UInt64 = 0
        var sharedInUse = 0
        var reservedInUse = 0
        /// Leases holding a slot.
        var running: [UInt64: Lease] = [:]
        /// Leases written off: no slot, owner still held.
        var parked: [UInt64: Lease] = [:]
        /// First in line first.
        var waiters: [Waiter] = []
        var early: [UInt64: Early] = [:]
    }

    public let shared: Int
    public let reserved: Int
    public let parkedCap: Int
    private let table = Mutex(Table())
    private let sleep: @Sendable (ContinuousClock.Instant) async -> Void

    /// - Parameter sleep: Returns at the instant given, or when its task is cancelled. Tests pass one they end.
    public init(
        shared: Int,
        reserved: Int = 0,
        parkedCap: Int,
        sleep: @escaping @Sendable (ContinuousClock.Instant) async -> Void = { try? await Task.sleep(until: $0, clock: .continuous) }
    ) {
        self.shared = max(shared, 0)
        self.reserved = max(reserved, 0)
        self.parkedCap = max(parkedCap, 0)
        self.sleep = sleep
    }

    // MARK: Waiting

    /// Waits for a slot for owner's read. Nil, at once, when owner has a read running or parked or waiting, the deadline
    /// has passed or the task is cancelled; nil later when the deadline passes or the task is cancelled first.
    ///
    /// - Parameter mayUseReserved: Whether the read may take a reserved slot, which it takes before a shared one.
    public func acquire(owner: Owner, mayUseReserved: Bool, until deadline: ContinuousClock.Instant) async -> Lease? {
        guard !Task.isCancelled else { return nil }
        let first = table.withLock { table -> (lease: Lease?, waiter: UInt64?) in
            guard !table.holds(owner) else { return (nil, nil) }
            if let lease = table.grant(owner, mayUseReserved: mayUseReserved, shared: shared, reserved: reserved) {
                return (lease, nil)
            }
            guard ContinuousClock.now < deadline else { return (nil, nil) }
            table.nextID += 1
            table.waiters.append(Waiter(id: table.nextID, owner: owner, mayUseReserved: mayUseReserved))
            return (nil, table.nextID)
        }
        guard let id = first.waiter else { return first.lease }
        let timer = Task { [sleep] in
            await sleep(deadline)
            guard !Task.isCancelled else { return }
            self.abandon(id)
        }
        defer { timer.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let decided = table.withLock { table -> Lease?? in
                    if let early = table.early.removeValue(forKey: id) {
                        if case let .granted(lease) = early { return .some(lease) }
                        return .some(nil)
                    }
                    guard let index = table.waiters.firstIndex(where: { $0.id == id }) else { return .some(nil) }
                    table.waiters[index].continuation = continuation
                    return .none
                }
                if case let .some(lease) = decided { continuation.resume(returning: lease) }
            }
        } onCancel: {
            abandon(id)
        }
    }

    /// Ends a wait without a slot. Nothing happens to a waiter already granted one.
    private func abandon(_ id: UInt64) {
        let continuation = table.withLock { table -> CheckedContinuation<Lease?, Never>? in
            guard let index = table.waiters.firstIndex(where: { $0.id == id }) else { return nil }
            let waiter = table.waiters.remove(at: index)
            if waiter.continuation == nil { table.early[id] = .abandoned }
            return waiter.continuation
        }
        continuation?.resume(returning: nil)
    }

    // MARK: Returning

    /// The read returned: its slot, or its place among the parked, frees with its owner.
    public func release(_ lease: Lease) {
        let granted = table.withLock { table -> [(CheckedContinuation<Lease?, Never>, Lease)] in
            guard lease.epoch == table.epoch else { return [] }
            if table.running.removeValue(forKey: lease.id) != nil {
                table.free(slotOf: lease)
            } else if table.parked.removeValue(forKey: lease.id) == nil {
                return []
            }
            return table.grantWaiters(shared: shared, reserved: reserved)
        }
        for (continuation, lease) in granted {
            continuation.resume(returning: lease)
        }
    }

    /// Writes off a read that outlived its lease: its slot frees for the next read, and its owner stays held until it
    /// returns. Only once per lease, and not at the parked cap.
    ///
    /// - Returns: Whether it was written off now.
    @discardableResult
    public func writeOff(_ lease: Lease) -> Bool {
        let outcome = table.withLock { table -> (Bool, [(CheckedContinuation<Lease?, Never>, Lease)]) in
            guard lease.epoch == table.epoch, table.parked.count < parkedCap,
                  table.running.removeValue(forKey: lease.id) != nil
            else { return (false, []) }
            table.free(slotOf: lease)
            table.parked[lease.id] = lease
            return (true, table.grantWaiters(shared: shared, reserved: reserved))
        }
        for (continuation, lease) in outcome.1 {
            continuation.resume(returning: lease)
        }
        return outcome.0
    }

    /// Empties the table, for a test that starts afresh: every waiter gets no slot, and leases granted before it change
    /// nothing when they come back.
    public func reset() {
        let waiting = table.withLock { table -> [CheckedContinuation<Lease?, Never>] in
            let waiting = table.waiters.compactMap(\.continuation)
            for waiter in table.waiters where waiter.continuation == nil {
                table.early[waiter.id] = .abandoned
            }
            let early = table.early
            table = Table(epoch: table.epoch &+ 1, nextID: table.nextID)
            table.early = early
            return waiting
        }
        for continuation in waiting {
            continuation.resume(returning: nil)
        }
    }

    // MARK: What tests read

    /// The owners whose reads hold a slot now.
    public var holders: Set<Owner> {
        table.withLock { Set($0.running.values.map(\.owner)) }
    }

    /// The owners whose reads were written off and haven't returned.
    public var parkedOwners: Set<Owner> {
        table.withLock { Set($0.parked.values.map(\.owner)) }
    }

    /// The owners waiting for a slot, first in line first.
    public var waiting: [Owner] {
        table.withLock { $0.waiters.map(\.owner) }
    }

    /// Whether no read holds a slot or is parked, and nobody waits.
    public var isIdle: Bool {
        table.withLock { $0.running.isEmpty && $0.parked.isEmpty && $0.waiters.isEmpty }
    }
}

fileprivate extension OwnerSlots.Table {
    /// Whether owner has a read running, parked or waiting.
    func holds(_ owner: Owner) -> Bool {
        running.values.contains { $0.owner == owner } || parked.values.contains { $0.owner == owner }
            || waiters.contains { $0.owner == owner }
    }

    /// A slot for owner if one is free: a reserved one first when it may use one.
    mutating func grant(_ owner: Owner, mayUseReserved: Bool, shared: Int, reserved: Int) -> OwnerSlots.Lease? {
        let isReserved: Bool
        if mayUseReserved, reservedInUse < reserved {
            isReserved = true
            reservedInUse += 1
        } else if sharedInUse < shared {
            isReserved = false
            sharedInUse += 1
        } else {
            return nil
        }
        nextID += 1
        let lease = OwnerSlots.Lease(owner: owner, isReserved: isReserved, id: nextID, epoch: epoch)
        running[lease.id] = lease
        return lease
    }

    mutating func free(slotOf lease: OwnerSlots.Lease) {
        if lease.isReserved {
            reservedInUse -= 1
        } else {
            sharedInUse -= 1
        }
    }

    /// Hands free slots to the waiters first in line that may take them. A waiter that hasn't registered yet finds its
    /// lease when it does.
    mutating func grantWaiters(shared: Int, reserved: Int) -> [(CheckedContinuation<OwnerSlots.Lease?, Never>, OwnerSlots.Lease)] {
        var resumed: [(CheckedContinuation<OwnerSlots.Lease?, Never>, OwnerSlots.Lease)] = []
        var index = 0
        while index < waiters.count {
            let waiter = waiters[index]
            guard let lease = grant(waiter.owner, mayUseReserved: waiter.mayUseReserved, shared: shared, reserved: reserved) else {
                index += 1
                continue
            }
            waiters.remove(at: index)
            if let continuation = waiter.continuation {
                resumed.append((continuation, lease))
            } else {
                early[waiter.id] = .granted(lease)
            }
        }
        return resumed
    }
}
