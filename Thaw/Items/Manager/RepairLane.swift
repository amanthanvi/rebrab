//
//  RepairLane.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import DequeModule
import Foundation
import MenuBarModel

/// Makes the automatic repair passes follow one another.
///
/// Each pass writes the same position table and re-applies the same
/// restriction, and each suspends between its writes. Run from separate tasks
/// they interleave: one pass plans against an order the other is half way
/// through changing. The lane admits one pass at a time, in the order they
/// asked, so every pass reads a bar the previous one has finished with.
///
/// Only the writing part of a pass belongs in the lane. A pass that holds it
/// through its debounce or its settle waits makes the others late for nothing.
///
/// Work the user asked for waits only for the pass that is writing right now,
/// never for the automatic passes queued behind it. A single-item move keeps
/// its own permit and takes the lane only when it finds it free.
///
/// Exclusive maintenance drains wait for active and taken-over holders to leave
/// without taking them over, and normal waiters never take over an exclusive hold.
@MainActor
final class RepairLane {
    /// Proof of admission; hand it back to ``leave(_:)``.
    struct Hold: Equatable {
        let work: RepairOrchestrator.Work
        let token: UInt64
        /// Exclusive maintenance holds never take over an active holder and cannot be taken over as stale.
        let isExclusive: Bool
        /// The lane that admitted it, so a permit made from the hold can be checked there.
        fileprivate(set) weak var lane: RepairLane?

        init(work: RepairOrchestrator.Work, token: UInt64, lane: RepairLane?, isExclusive: Bool = false) {
            self.work = work
            self.token = token
            self.isExclusive = isExclusive
            self.lane = lane
        }

        static func == (lhs: Hold, rhs: Hold) -> Bool {
            lhs.work == rhs.work && lhs.token == rhs.token
        }

        /// The token a store checks before each write made under this hold.
        var writeHold: PositionWriteHold? {
            lane?.writeHold(for: self)
        }
    }

    /// Outcome of an exclusive maintenance entrance that refuses stale takeovers.
    enum ExclusiveEnterResult: Equatable {
        case admitted(Hold)
        case cancelled
        case timedOut
    }

    /// Who is waiting. Decides the place in line, not who may enter.
    enum Priority: Sendable {
        /// The user asked for this and is watching for it.
        case user
        /// Thaw decided to do this on its own.
        case automatic
    }

    /// How long one pass may hold the lane before the next takes it over. No
    /// pass comes near this; it is there so a pass that never returns cannot
    /// stop every later repair for the rest of the session.
    static nonisolated let defaultStaleAfter: Duration = .seconds(30)

    /// This lane's ``defaultStaleAfter``, which is the app's. A test of the
    /// order, not of a stale holder, passes a longer one, so a runner that
    /// stalls can't make its holder look abandoned.
    let staleAfter: Duration
    let timerClock: TimerClock

    init(
        staleAfter: Duration = RepairLane.defaultStaleAfter,
        timerClock: TimerClock = .live
    ) {
        self.staleAfter = staleAfter
        self.timerClock = timerClock
    }

    enum WaitOutcome {
        case admitted
        case cancelled
        case timedOut
    }

    struct Waiter {
        let hold: Hold
        let priority: Priority
        let continuation: CheckedContinuation<WaitOutcome, Never>
    }

    var holder: Hold?
    var heldSince: ContinuousClock.Instant?
    var waiters: Deque<Waiter> = [] // user work first, each kind in the order it asked
    var nextToken: UInt64 = 0
    private(set) var takeovers = 0
    /// Called when the last holder leaves the lane via `leave(_:)` (including cancelled-after-admission leaves).
    /// Does not run on stale takeover (`expireIfStale`); after a stale takeover, a paused edit waits for the next
    /// ordinary lane idle.
    var onIdle: (@MainActor () -> Void)?

    /// The pass in the lane right now.
    var current: RepairOrchestrator.Work? {
        holder?.work
    }

    /// The hold of the pass whose task this is, set while the pass writes, so
    /// a move or edit it makes reuses the lane instead of waiting on itself.
    @TaskLocal static var ambient: Hold?

    /// Whether hold is the lane's holder still. A hold taken over as stale is not.
    func isHolding(_ hold: Hold) -> Bool {
        holder == hold
    }

    /// The task that entered with the current hold.
    var holderTask: Int?

    static func currentTaskID() -> Int? {
        withUnsafeCurrentTask { $0?.hashValue }
    }

    /// The hold this task is writing under: one it entered with itself, or a
    /// pass's hold in ``ambient``. A move or edit made inside a pass uses it
    /// rather than waiting for the lane its own pass holds.
    var heldByCurrentTask: Hold? {
        if let ambient = Self.ambient, isHolding(ambient) { return ambient }
        guard let holder, let task = Self.currentTaskID(), task == holderTask else { return nil }
        return holder
    }

    /// The token a store checks before each write made under hold. A check
    /// that passes is a write about to happen, so the holder is alive: it
    /// restarts the holder's staleAfter clock.
    func writeHold(for hold: Hold) -> PositionWriteHold {
        PositionWriteHold(label: hold.work.rawValue) { [weak self] in
            guard let self, isHolding(hold) else { return false }
            heldSince = timerClock.now()
            return true
        }
    }

    /// A task whose hold was taken over as stale, which must not queue for
    /// the lane again as if nothing happened.
    struct TakenOver: Error {}

    /// The tasks, and the holds, the lane took over. A hold given back with
    /// leave() is not among them.
    var takenOverTasks: Set<Int> = []
    var takenOverTokens: Set<UInt64> = []

    /// Whether an exclusive maintenance drain is waiting in line.
    var hasExclusiveWaiter: Bool {
        waiters.contains { $0.hold.isExclusive }
    }

    /// Whether this task's own hold was taken over as stale.
    var ownHoldWasTakenOver: Bool {
        if let ambient = Self.ambient, takenOverTokens.contains(ambient.token) { return true }
        guard let task = Self.currentTaskID() else { return false }
        return takenOverTasks.contains(task)
    }

    private func noteTakeover() {
        takeovers += 1
        if let holderTask { takenOverTasks.insert(holderTask) }
        if let holder { takenOverTokens.insert(holder.token) }
    }

    /// Passes queued behind the holder, first in line first.
    var queued: [RepairOrchestrator.Work] {
        waiters.map(\.hold.work)
    }

    /// Whether something the user asked for is in line. An automatic pass
    /// that has not written yet checks this and steps aside.
    var userWorkIsWaiting: Bool {
        waiters.contains { $0.priority == .user }
    }

    /// Waits for the lane. Returns nil when the task was cancelled while it
    /// queued, which is how a superseded pass drops out of line.
    func enter(
        _ work: RepairOrchestrator.Work,
        priority: Priority = .automatic
    ) async -> Hold? {
        await enter(work, priority: priority, at: timerClock.now())
    }

    func enter(
        _ work: RepairOrchestrator.Work,
        priority: Priority = .automatic,
        at now: ContinuousClock.Instant
    ) async -> Hold? {
        guard !Task.isCancelled else { return nil }
        nextToken += 1
        let hold = Hold(work: work, token: nextToken, lane: self)
        if let currentHolder = holder,
           !currentHolder.isExclusive,
           !hasExclusiveWaiter,
           let heldSince,
           heldSince.duration(to: now) > staleAfter
        {
            // The holder never came back. Its eventual leave() carries an old
            // token and is ignored, and the store refuses its later writes.
            noteTakeover()
            admit(hold, at: now)
            holderTask = Self.currentTaskID()
            return hold
        }
        guard holder != nil || hasExclusiveWaiter else {
            admit(hold, at: now)
            holderTask = Self.currentTaskID()
            return hold
        }
        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                enqueue(Waiter(hold: hold, priority: priority, continuation: continuation))
                armStaleTimer()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelWaiter(hold)
            }
        }
        guard outcome == .admitted else { return nil }
        // Cancelled in the same turn it was admitted: give the lane straight back.
        guard !Task.isCancelled else {
            leave(hold)
            return nil
        }
        if holder == hold { holderTask = Self.currentTaskID() }
        return hold
    }

    /// Takes the lane only if nobody holds it, without waiting. For a write
    /// made in one synchronous step, which cannot suspend to queue.
    func enterIfFree(
        _ work: RepairOrchestrator.Work
    ) -> Hold? {
        enterIfFree(work, at: timerClock.now())
    }

    func enterIfFree(
        _ work: RepairOrchestrator.Work,
        at now: ContinuousClock.Instant
    ) -> Hold? {
        guard holder == nil, !hasExclusiveWaiter else { return nil }
        nextToken += 1
        let hold = Hold(work: work, token: nextToken, lane: self)
        admit(hold, at: now)
        holderTask = Self.currentTaskID()
        return hold
    }

    /// Hands the lane to the next pass in line.
    func leave(_ hold: Hold) {
        guard holder == hold else {
            // A holder taken over as stale has come back; it is done with the lane.
            if let task = Self.currentTaskID() { takenOverTasks.remove(task) }
            takenOverTokens.remove(hold.token)
            if holder == nil, !waiters.isEmpty { admitNextWaiter() }
            return
        }
        holder = nil
        heldSince = nil
        holderTask = nil
        guard !waiters.isEmpty else { onIdle?(); return }
        admitNextWaiter()
    }

    /// Turns away the automatic passes in line that match, as if each had been cancelled.
    /// Returns the work turned away, first in line first.
    @discardableResult
    func dropAutomaticWaiters(where matches: (RepairOrchestrator.Work) -> Bool) -> [RepairOrchestrator.Work] {
        let isDropped: (Waiter) -> Bool = { $0.priority == .automatic && matches($0.hold.work) }
        let dropped = waiters.filter(isDropped)
        waiters.removeAll(where: isDropped)
        for waiter in dropped {
            waiter.continuation.resume(returning: .cancelled)
        }
        return dropped.map(\.hold.work)
    }

    /// The holder the stale timer is armed for.
    var staleTimerHolder: Hold?
    var staleTimerTask: Task<Void, Never>?

    /// Waiters must not depend on a later caller to notice a holder that never
    /// came back: once the holder is past staleAfter, the lane goes to the
    /// first waiter. Exclusive holders and exclusive waiters never participate in stale takeovers.
    func armStaleTimer() {
        guard let holder, !holder.isExclusive,
              !hasExclusiveWaiter,
              !waiters.isEmpty,
              let heldSince, staleTimerHolder != holder
        else { return }
        staleTimerTask?.cancel()
        staleTimerHolder = holder
        let deadline = heldSince + staleAfter
        let sleepUntil = timerClock.sleepUntil
        staleTimerTask = Task { @MainActor [weak self] in
            await sleepUntil(deadline)
            guard !Task.isCancelled else { return }
            self?.expireIfStale(holder)
        }
    }

    private func expireIfStale(_ stale: Hold) {
        staleTimerHolder = nil
        staleTimerTask = nil
        guard !hasExclusiveWaiter else { return }
        guard holder == stale, let heldSince, heldSince.duration(to: timerClock.now()) > staleAfter else {
            if !waiters.isEmpty { armStaleTimer() }
            return
        }
        noteTakeover()
        holder = nil
        self.heldSince = nil
        holderTask = nil
        admitNextWaiter()
    }

    func admitNextWaiter() {
        guard let first = waiters.first else { return }
        // An exclusive drain never enters while a previously taken-over repair may still be running.
        if first.hold.isExclusive, !takenOverTokens.isEmpty { return }
        let next = waiters.removeFirst()
        admit(next.hold, at: timerClock.now())
        next.continuation.resume(returning: .admitted)
        if !waiters.isEmpty { armStaleTimer() }
    }

    /// User work goes behind the user work already waiting and ahead of every
    /// automatic pass.
    func enqueue(_ waiter: Waiter) {
        guard waiter.priority == .user,
              let firstAutomatic = waiters.firstIndex(where: { $0.priority == .automatic })
        else {
            waiters.append(waiter)
            return
        }
        waiters.insert(waiter, at: firstAutomatic)
    }

    func admit(_ hold: Hold, at now: ContinuousClock.Instant) {
        holder = hold
        heldSince = now
        holderTask = nil
    }

    func cancelWaiter(_ hold: Hold) {
        guard let index = waiters.firstIndex(where: { $0.hold == hold }) else {
            // Already admitted; enter() notices the cancellation and leaves.
            return
        }
        waiters.remove(at: index).continuation.resume(returning: .cancelled)
        resumeSchedulingAfterWaiterRemoved()
    }
}
