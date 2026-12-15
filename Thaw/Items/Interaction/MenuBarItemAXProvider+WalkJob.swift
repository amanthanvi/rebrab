//
//  MenuBarItemAXProvider+WalkJob.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AsyncAlgorithms
import Cocoa
import MenuBarModel
import os.lock
import Synchronization
import ThawConcurrency

/// One walk read's verdict, settled once by whichever comes first: the read returning, its budget running out, or the
/// walk being cancelled. The read's thread and its budget timer settle it, off Swift's shared threads, so a busy
/// cooperative pool can't strike a read that finished in time.
nonisolated final class WalkReadRun: Sendable {
    typealias Read = (raw: [MenuBarItemAXProvider.RawItem], completed: Bool, failedLookup: MenuBarItemAXProvider.FailedLookup?)

    /// Why a read was late.
    enum Lateness: Equatable, Sendable {
        /// Its budget ran out before it returned, or it stopped between children at its budget.
        case budget
        /// Its extras-bar lookup timed out (MenuBarItemAXProvider.isTimeout(_:)), after elapsed.
        case lookupTimedOut(elapsed: Duration)
    }

    enum Verdict: Equatable, Sendable {
        case answered([MenuBarItemAXProvider.RawItem])
        case timedOut(Lateness)
        case cancelled
    }

    /// What a read that returned says: its items, when it finished and its lookup didn't time out; else late, and why.
    static func verdict(for read: Read) -> Verdict {
        if let lookup = read.failedLookup, MenuBarItemAXProvider.isTimeout(lookup) {
            return .timedOut(.lookupTimedOut(elapsed: lookup.elapsed))
        }
        return read.completed ? .answered(read.raw) : .timedOut(.budget)
    }

    private struct State {
        var verdict: Verdict?
        var waiter: CheckedContinuation<Verdict, Never>?
        var outOfTime = false
        var returned: Read?
        var onReturn: (@Sendable (Read) -> Void)?
    }

    private let state = Mutex(State())

    /// Whether the budget has run out, so the read stops at its next child.
    var isOutOfTime: Bool {
        state.withLock { $0.outOfTime }
    }

    /// The budget ran out: the read is late.
    func budgetRanOut() {
        state.withLock { $0.outOfTime = true }
        settle(.timedOut(.budget))
    }

    /// The walk stopped waiting for the read, which runs on.
    func cancel() {
        settle(.cancelled)
    }

    /// The read returned, on its own thread. Only a read that finished, before its budget ran out, and whose lookup didn't
    /// time out, answers; any other is late, and never an answer.
    func finish(_ read: Read) {
        let handler = state.withLock { state -> (@Sendable (Read) -> Void)? in
            state.returned = read
            return state.onReturn
        }
        settle(Self.verdict(for: read))
        handler?(read)
    }

    /// Calls handler with the read once it returns: now, if it has.
    func whenReturned(_ handler: @escaping @Sendable (Read) -> Void) {
        let returned = state.withLock { state -> Read? in
            if let returned = state.returned { return returned }
            state.onReturn = handler
            return nil
        }
        if let returned { handler(returned) }
    }

    /// Waits for the verdict. A cancelled wait settles it as cancelled, unless the read already had one.
    func verdict() async -> Verdict {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let settled = state.withLock { state -> Verdict? in
                    if let verdict = state.verdict { return verdict }
                    state.waiter = continuation
                    return nil
                }
                if let settled { continuation.resume(returning: settled) }
            }
        } onCancel: {
            cancel()
        }
    }

    private func settle(_ verdict: Verdict) {
        let waiter = state.withLock { state -> CheckedContinuation<Verdict, Never>?? in
            guard case .none = state.verdict else { return nil }
            state.verdict = verdict
            defer { state.waiter = nil }
            return .some(state.waiter)
        }
        if case let .some(.some(waiter)) = waiter { waiter.resume(returning: verdict) }
    }
}

/// One app's read in the resilient walk: a slot, then a thread of its own whose budget starts with it, and what the walk
/// does with each outcome.
///
/// A slot is held until the read returns. A walk's job stops waiting at the read's budget, but the read keeps its slot,
/// so a walk can't run more reads than the slots by giving up on them. A read that outlives its lease (its budget plus
/// WalkReader.leaseBeyondBudget) is written off once: its slot goes to the next read, and its owner stays held, and in
/// flight in the slow-responder ledger, until it returns. So the walk has at most walkConcurrency reads running
/// (reservedWalkSlots more for an interactive walk's required owners), plus at most parkedWalkReadCap parked reads, each
/// of a different owner that no read starts for until it returns. At the cap a lease isn't written off.
///
/// How long a read takes: its first call, the extras-bar lookup, times out at 0.25 s (AXHelpers.application(for:)), and
/// a lookup that fails with cannotComplete after that whole timeout (less MenuBarItemAXProvider.lookupTimeoutTolerance)
/// counts as a timeout, never an empty answer; a sooner failure is an empty answer. Each later call has the walk's 0.25 s timeout, and the read stops between children once its budget is out.
/// That is about 0.9 s at worst for an ordinary app, and about 2 s for MenuBarAgent, whose overflow button's frame takes
/// the app-wide 1.0 s timeout. An AX call that ignores its timeout has no bound; the lease is for it.
nonisolated extension MenuBarItemAXProvider {
    private static let jobLog = DiagLog(category: "MenuBarItemAXProvider")

    /// What a job needs of one app.
    struct WalkApp: Sendable {
        let running: NSRunningApplication
        let bundleID: String
        let ourBundleID: String?
        let formerHosts: Set<String>

        var pid: pid_t {
            running.processIdentifier
        }
    }

    /// What a walk learns from its jobs.
    struct WalkTally {
        var truncated = false
        /// Owners skipped or struck as slow, with their bundles.
        var slowOwners: [pid_t: String] = [:]
        /// Owners whose read never started (ProbeOutcome.notAsked), with their bundles.
        var notAsked: [pid_t: String] = [:]
        /// Reads that started: on a thread of their own, or Thaw's own read.
        var appsProbed = 0
        var appsWithExtrasBar = 0
        /// Apps that answered with no extras bar lately, whose empty answer stands for this pass.
        var appsLeftOut = 0
        /// Owners that answered this pass with no items, so a drawn one can be told apart.
        var answeredEmpty = Set<pid_t>()
    }

    /// Reads one app. Its budget starts when its read does, on the read's thread; a read the walk gave up on (no slot
    /// by the deadline, or the walk cancelled) never starts.
    ///
    /// - Parameter mayUseReserved: Whether it's a required owner of an interactive walk, which may take a reserved slot.
    static func walkJob(
        _ app: WalkApp,
        reader: WalkReader,
        mayUseReserved: Bool,
        until deadline: ContinuousClock.Instant
    ) async -> ProbeOutcome {
        let pid = app.pid
        guard let lease = await reader.slots.acquire(owner: pid, mayUseReserved: mayUseReserved, until: deadline) else {
            return .notAsked(owner: pid, appBundleID: app.bundleID)
        }
        // Granted as the walk was cancelled: handed back unused.
        guard !Task.isCancelled else {
            reader.slots.release(lease)
            return .notAsked(owner: pid, appBundleID: app.bundleID)
        }
        let run = WalkReadRun()
        let started = reader.startThread("com.amanthanvi.rebrab.menu-bar-walk \(app.bundleID)") {
            let readEnd = ContinuousClock.now + reader.perAppBudget
            let stopBudget = reader.timers.schedule(.budget, pid, reader.perAppBudget) { run.budgetRanOut() }
            let stopLease = reader.timers.schedule(.lease, pid, reader.slotLease) {
                writeOffParkedRead(lease, of: app, slots: reader.slots)
            }
            let read = reader.read(app.running, app.bundleID, app.ourBundleID, app.formerHosts) {
                run.isOutOfTime || ContinuousClock.now >= readEnd
            }
            stopBudget()
            stopLease()
            reader.slots.release(lease)
            run.finish(read)
        }
        guard started else {
            reader.slots.release(lease)
            jobLog.warning("menuBarItems: \(app.bundleID)'s read thread didn't start; not asked")
            return .notAsked(owner: pid, appBundleID: app.bundleID)
        }
        switch await run.verdict() {
        case let .answered(raw):
            return .answered(owner: pid, appBundleID: app.bundleID, raw: raw)
        case let .timedOut(reason):
            return .timedOut(owner: pid, appBundleID: app.bundleID, late: run, reason: reason)
        case .cancelled:
            return .cancelled(owner: pid, appBundleID: app.bundleID, late: run)
        }
    }

    /// The read outlived its lease: once, and below the parked cap, its slot goes to the next read, and its owner stays
    /// held, and in flight in the ledger, until it returns.
    private static func writeOffParkedRead(_ lease: WalkSlots.Lease, of app: WalkApp, slots: WalkSlots) {
        guard slots.writeOff(lease) else { return }
        slowResponders.withLock { $0.parked(app.pid) }
        jobLog.warning(
            "menuBarItems: \(app.bundleID)'s read outlived its slot lease; its thread is parked until it returns (\(slots.parkedOwners.count) parked)"
        )
    }

    /// What the walk does with one job's outcome. A read that started is attempted in this pass, so its late answer is
    /// accepted; one that never started isn't, and keeps its place in the rotation.
    ///
    /// - Parameter waitsForDrawnRead: Owners whose empty answer waits for the drawn read after the walk. See DrawnOnlyItems.
    static func collect(
        _ outcome: ProbeOutcome,
        into tally: inout WalkTally,
        state: inout MenuBarScanState<RawItem>,
        generation: UInt64,
        waitsForDrawnRead: Set<pid_t>
    ) {
        switch outcome {
        case let .notAsked(owner, appBundleID):
            // No strike, no ledger record, no late answer: its retained items stand.
            tally.truncated = true
            tally.notAsked[owner] = appBundleID
        case let .cancelled(owner, _, late):
            // Foreground geometry can interrupt discovery. Keep this answer when it arrives, but don't label the owner a
            // slow responder.
            tally.appsProbed += 1
            tally.truncated = true
            state.didAttempt(owner: owner, generation: generation)
            deliverLate(late, owner: owner, generation: generation)
        case let .timedOut(owner, appBundleID, late, reason):
            tally.appsProbed += 1
            state.didAttempt(owner: owner, generation: generation)
            let (cooldown, strikes) = slowResponders.withLock { ($0.timedOut(owner), $0.strikes(for: owner)) }
            jobLog.warning(
                "menuBarItems: \(appBundleID) exceeded its per-app deadline (miss \(strikes), \(describe(reason))); skipping it for \(cooldown)"
            )
            tally.truncated = true
            tally.slowOwners[owner] = appBundleID
            // After the strike, so a read already back takes its owner out of flight.
            deliverLate(late, owner: owner, generation: generation)
        case let .answered(owner, _, raw):
            tally.appsProbed += 1
            state.didAttempt(owner: owner, generation: generation)
            slowResponders.withLock { $0.answered(owner) }
            if raw.isEmpty {
                tally.answeredEmpty.insert(owner)
                guard !waitsForDrawnRead.contains(owner) else { return }
            } else {
                tally.appsWithExtrasBar += 1
            }
            state.record(raw, owner: owner, generation: generation)
        }
    }

    // MARK: Late answers

    /// Late answers from apps that missed their deadline, merged by the next
    /// walk so a slow app's icon is one pass late instead of absent.
    struct LateAnswer: Sendable {
        let ownerPID: pid_t
        let generation: UInt64
        let raw: [RawItem]
    }

    private static let lateAnswers = AsyncChannel<LateAnswer>()
    private static let lateAnswerPumpStarted = Atomic<Bool>(false)
    private static let mergedLateAnswers = OSAllocatedUnfairLock(
        initialState: [pid_t: LateAnswer]()
    )

    /// The answer the next walk merges from a late read: only one that finished. A read cut short never is, so the
    /// owner's retained items stand.
    static func lateAnswer(from read: WalkReadRun.Read, owner: pid_t, generation: UInt64) -> LateAnswer? {
        guard case let .answered(raw) = WalkReadRun.verdict(for: read) else { return nil }
        return LateAnswer(ownerPID: owner, generation: generation, raw: raw)
    }

    /// Why the strike line says the read was late.
    static func describe(_ reason: WalkReadRun.Lateness) -> String {
        switch reason {
        case .budget:
            "its budget ran out"
        case let .lookupTimedOut(elapsed):
            "its extras-bar lookup failed with cannotComplete after \(Int((elapsed / .milliseconds(1)).rounded())) ms"
        }
    }

    /// Once a late read returns, its owner is out of flight, and a read that finished is sent for the next walk.
    private static func deliverLate(_ run: WalkReadRun, owner: pid_t, generation: UInt64) {
        run.whenReturned { read in
            slowResponders.withLock { $0.lateAnswerArrived(owner) }
            guard let answer = lateAnswer(from: read, owner: owner, generation: generation) else { return }
            Task {
                await lateAnswers.send(answer)
            }
        }
    }

    /// Starts the pump for late answers once. Each pump is a consumer that
    /// never ends, so every later call must find the flag set and return.
    private static func startLateAnswerPump() {
        guard lateAnswerPumpStarted.compareExchange(expected: false, desired: true, ordering: .relaxed).exchanged else {
            return
        }
        Task {
            for await answer in lateAnswers {
                mergedLateAnswers.withLock { answers in
                    if (answers[answer.ownerPID]?.generation ?? 0) <= answer.generation {
                        answers[answer.ownerPID] = answer
                    }
                }
            }
        }
    }

    /// Records the late answers that arrived since the last walk, whose passes accept them.
    static func mergeLateAnswers(into state: inout MenuBarScanState<RawItem>) {
        startLateAnswerPump()
        let late = mergedLateAnswers.withLock { dict -> [LateAnswer] in
            let drained = Array(dict.values)
            dict.removeAll()
            return drained
        }
        guard !late.isEmpty else { return }
        for answer in late {
            state.record(answer.raw, owner: answer.ownerPID, generation: answer.generation)
        }
        jobLog.info("menuBarItems: merged \(late.count) late answer(s) from slow responders")
    }

    // MARK: The walk's deadline

    private static let budgetWarnedAt = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)

    /// The walk reached its deadline with apps left. A warning at most once a minute; when reads were left without a slot
    /// the summary line's not-started count says why, so the line is a debug one.
    static func noteBudgetExhausted(_ budget: Duration, tally: WalkTally, selected: Int) {
        let message = "menuBarItems: global budget \(budget) exhausted after \(tally.appsProbed)/\(selected) selected app(s); returning incomplete"
        let now = ContinuousClock.now
        let warns = tally.notAsked.isEmpty && budgetWarnedAt.withLock { last in
            guard last.map({ now - $0 >= .seconds(60) }) ?? true else { return false }
            last = now
            return true
        }
        if warns {
            jobLog.warning("\(message)")
        } else {
            jobLog.debug("\(message)")
        }
    }
}
