//
//  RepairOrchestrator.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// The front door for work that rewrites the bar's order.
///
/// Callers say what they want done and why (``request(_:cause:)``), wait their
/// turn (``enter(_:priority:)``), write, and hand the turn back
/// (``leave(_:)``). The orchestrator keeps the account in a ``RepairLedger``
/// and the queue in a ``RepairLane``, and logs what each run stood for.
///
/// It decides order, not content: what a piece of work writes is its own
/// business.
@MainActor
final class RepairOrchestrator {
    /// A piece of work that writes the bar's order and takes the lane to do it.
    enum Work: String, CaseIterable, Sendable {
        case structuralNormalization
        case postRestrictionRepair
        case overflowRebalance
        case deferredLayoutReconcile
        case arrivalOrderRestore
        /// An order the user authored: a pane drop, a keyboard move, a sort,
        /// a group edit.
        case authoredOrderApply
        /// A profile's sections and order being put on the bar.
        case profileLayoutApply
        /// The once-a-launch pruning of dead rows.
        case storeHygiene
        /// The settled restore a reveal owes the bar: boundary, control order,
        /// then the revealed sections' authored order.
        case revealReconcile
        /// Pinning the visible order just before a section is revealed.
        case preRevealOrder
        /// A concealed section's weights, written for a Layout edit in Manual.
        case manualLayoutEdit
        /// One item moved, or a set of items seated in a section, inside the move permit.
        case itemMove
        /// The recorded Visible order written back after the bar drifted from it (DriftCorrection).
        case driftCorrection
        /// A stand-in key merged into its app's own key in the section record (#296). Writes no order-table key.
        case standInMerge
        /// Exclusive drain before resetting permissions. Writes no order-table key.
        case permissionReset
    }

    /// What asked for a piece of work. ``RepairCauseTraits`` says what each cause does to other passes.
    enum Cause: String, CaseIterable, Sendable {
        /// The user finished ⌘-dragging an icon on the bar.
        case userDragEnded
        /// A move Thaw made was honoured and needs pinning as weights.
        case moveFulfilled
        /// An ambient cache pass found the control items or Siri out of order.
        case structuralDriftObserved
        /// A structural write was put off because a reveal or hide was in flight.
        case revealHideTransition
        /// A startup, relaunch, or display settling period ended.
        case settled
        /// The restriction was torn down and rebuilt, reflowing the bar.
        case restrictionChanged
        /// A cache pass published a new inventory.
        case cachePublished
        /// The system's own overflow control appeared or changed.
        case nativeOverflowChanged
        /// A newly arrived item shuffled the recorded Visible order.
        case arrivalDisturbedOrder
        /// Drift correction saw the Visible order move away from an order that agreed with the record.
        case driftDetected
        /// A saved-layout apply was declined by a guard that expires.
        case layoutApplyBlocked
        /// The work woke at a bad moment and asked for itself again.
        case rearmed
        /// The user arranged items in Layout.
        case userEdit
        /// A profile was picked, or switched to by display, Space or Focus.
        case profileApplied
        /// A setting that reshapes the bar was changed.
        case settingChanged
        /// A section was revealed, or is about to be.
        case sectionRevealed
        /// A section is about to be revealed, before the restriction is released.
        case revealStarting
        /// The user started ⌘-dragging an icon on the bar.
        case userDragStarted
        /// The user opened an item from the Thaw Bar, search or a hint.
        case userClickedItem
        /// Thaw revealed a section by itself (always-show, zen restore), not the user.
        case policyReveal
        case displayChanged
        case spaceChanged
        case appLaunched
        case appTerminated
        /// Two passes in a row proved a stand-in key and its app's own key one icon (#296).
        case standInProven
    }

    private static let diagLog = DiagLog(category: "RepairOrchestrator")

    private(set) var ledger = RepairLedger()
    let lane: RepairLane
    private var budget = AutomaticWriteBudget()
    private var interruption = AutomaticPassInterruption()
    /// Writes counted when each automatic pass took the lane, so leaving can say how many it made.
    private var writesAtEntry = [Work: Int]()

    /// How many writers have finished. A plan made at one count is stale at another: something
    /// wrote the bar's order after the plan read it. Every write counts.
    private(set) var writeGeneration: UInt64 = 0

    /// staleAfter: how long one pass may hold the lane before the next takes it over. The app's is
    /// RepairLane.defaultStaleAfter; only a test passes another.
    init(staleAfter: Duration = RepairLane.defaultStaleAfter) {
        lane = RepairLane(staleAfter: staleAfter)
    }

    /// How long one pass may hold the lane before the next takes it over.
    var staleAfter: Duration {
        lane.staleAfter
    }

    // MARK: Asking

    /// Told when the user has changed the layout, by a drag or a Layout edit.
    var onUserLayoutChange: (@MainActor () -> Void)?

    /// Stamps a request with what asked for it.
    func request(_ work: Work, cause: Cause) {
        let traits = cause.traits
        if traits.isLayoutChangeByUser {
            onUserLayoutChange?()
        }
        if traits.callsOffPlannedWork {
            interruptAutomaticWork(by: cause)
        } else if traits.refillsBudget {
            budget.noteUserAction()
        }
        interruption.noteRequest(work, byUser: traits.keepsTurnOnUserInput)
        ledger.request(work, cause: cause)
    }

    /// Drops the requests of work whose scheduler declined to arm it.
    func withdraw(_ work: Work) {
        ledger.withdraw(work)
        interruption.forget(work)
    }

    /// Drops the requests of each of these.
    func withdraw(_ first: Work, _ others: Work...) {
        ([first] + others).forEach { withdraw($0) }
    }

    /// Calls off the automatic passes asked for before this user input or display change.
    /// One still waiting for the lane is turned away; one writing stops at its next check of ``userWorkIsWaiting``.
    func interruptAutomaticWork(by cause: Cause) {
        let traits = cause.traits
        if traits.refillsBudget {
            budget.noteUserAction()
        }
        let calledOff = interruption.noteUserInput()
        let withdrawn = Set(calledOff + lane.dropAutomaticWaiters(where: interruption.isCalledOff))
        for work in withdrawn {
            ledger.withdraw(work)
        }
        let stopping = lane.current.flatMap { interruption.isInterrupted($0) ? $0 : nil }
        guard !withdrawn.isEmpty || stopping != nil else { return }
        let names = withdrawn.map(\.rawValue).sorted().joined(separator: ", ")
        Self.diagLog.info(
            "\(cause.rawValue): \(traits.isUserAction ? "user input" : "the change") called off [\(names)]" + (stopping.map { "; \($0.rawValue) stops at its next check" } ?? "")
        )
    }

    // MARK: Taking a turn

    /// Waits for the lane. Call once the work has finished waiting on anything
    /// else and is about to write, and pair with ``leave(_:)``.
    ///
    /// Nil means the task was cancelled while it queued; the caller must return
    /// without writing.
    func enter(_ work: Work, priority: RepairLane.Priority = .automatic) async -> RepairLane.Hold? {
        guard priority == .user || budget.allowsAutomaticWrites() else {
            withdraw(work)
            Self.diagLog.debug("\(work.rawValue): automatic writes are paused; not running")
            return nil
        }
        guard priority == .user || !interruption.isCalledOff(work) else {
            withdraw(work)
            Self.diagLog.debug("\(work.rawValue): called off by user input; not running")
            return nil
        }
        let queuedAt = ContinuousClock.now
        let ahead = lane.current
        let takeoversBefore = lane.takeovers
        guard let hold = await lane.enter(work, priority: priority) else {
            Self.diagLog.debug("\(work.rawValue): superseded while queued")
            return nil
        }
        if lane.takeovers != takeoversBefore {
            Self.diagLog.error(
                "\(work.rawValue): took the lane from \(ahead?.rawValue ?? "unknown work"),"
                    + " which held it for over \(lane.staleAfter)"
            )
        }
        let run = ledger.begin(work)
        if priority == .automatic {
            writesAtEntry[work] = StoreWriteAudit.totalWrites
            interruption.noteStarted(work)
        }
        let queued = ahead.map { ", queued \(queuedAt.duration(to: .now)) behind \($0.rawValue)" } ?? ""
        Self.diagLog.debug("\(work.rawValue): running for \(describe(run))\(queued)")
        return hold
    }

    /// Takes the lane for an order the user just authored, ahead of every
    /// automatic pass that is waiting.
    func enterForUserEdit() async -> RepairLane.Hold? {
        request(.authoredOrderApply, cause: .userEdit)
        return await enter(.authoredOrderApply, priority: .user)
    }

    /// Cancels queued automatic repairs and waits up to `timeout` for any active lane turn to leave cleanly,
    /// returning an exclusive hold paired with ``leave(_:)`` that neither takes over an active repair nor can
    /// be taken over while held. Throws `CancellationError` if cancelled or `ToolError.repairDrainTimedOut` on timeout.
    func drainAndHoldForExclusiveMaintenance(timeout: Duration = .seconds(15)) async throws -> RepairLane.Hold {
        try Task.checkCancellation()
        let dropped = Set(lane.dropAutomaticWaiters { _ in true })
        for work in dropped {
            withdraw(work)
        }
        switch await lane.enterExclusive(.permissionReset, timeout: timeout) {
        case let .admitted(hold):
            if Task.isCancelled {
                lane.leave(hold)
                throw CancellationError()
            }
            _ = ledger.begin(.permissionReset)
            return hold
        case .cancelled:
            throw CancellationError()
        case .timedOut:
            throw MaintenanceTools.ToolError.repairDrainTimedOut
        }
    }

    /// Hands the lane to whoever is next.
    /// Whether user work is queued behind the pass in the lane. See
    /// ``RepairLane/userWorkIsWaiting``.
    /// User input that arrived after the automatic pass in the lane started counts too.
    var userWorkIsWaiting: Bool {
        lane.userWorkIsWaiting || lane.current.map(interruption.isInterrupted) == true
    }

    /// Called when the last holder leaves the lane and no waiter took over (including cancelled-after-admission
    /// leaves inside ``RepairLane/enter(_:priority:at:)``), so a paused explicit Layout apply can resume if a
    /// stopping operation (such as a refused backup restore) exited without committing.
    var onLaneIdle: (@MainActor () -> Void)? {
        get { lane.onIdle }
        set { lane.onIdle = newValue }
    }

    /// Whether no pass currently holds the repair lane.
    var isLaneIdle: Bool {
        lane.current == nil
    }

    func leave(_ hold: RepairLane.Hold) {
        let ran = ledger.end(hold.work)
        writeGeneration &+= 1
        interruption.noteFinished(hold.work)
        lane.leave(hold)
        Self.diagLog.debug("\(hold.work.rawValue): finished after \(ran)")
        guard let entry = writesAtEntry.removeValue(forKey: hold.work) else { return }
        let writes = StoreWriteAudit.totalWrites - entry
        Self.diagLog.info("\(hold.work.rawValue): pass made \(writes) write(s) in \(ran)")
        if writes > 0, budget.noteWritingPass() {
            Self.diagLog.warning(
                "automatic writes paused for \(AutomaticWriteBudget.pause): over \(AutomaticWriteBudget.limit) writing passes " +
                    "in \(AutomaticWriteBudget.window) with no user action"
            )
        }
    }

    /// Runs a write the user asked for (a Layout edit), queued at user
    /// priority: it waits only for the pass writing now, never for the
    /// automatic passes behind it. Inside a pass that holds the lane it writes
    /// under that pass's hold, so it never waits on itself. Returns nil when
    /// the task was cancelled while it queued.
    func writeNow<Result>(
        _ work: Work,
        cause: Cause,
        _ write: (borrowing StoreWritePermit) async -> Result
    ) async -> Result? {
        request(work, cause: cause)
        if lane.ownHoldWasTakenOver {
            withdraw(work)
            return nil
        }
        if let own = lane.heldByCurrentTask {
            withdraw(work)
            defer { writeGeneration &+= 1 }
            return await write(StoreWritePermit(own))
        }
        guard let hold = await lane.enter(work, priority: .user) else {
            withdraw(work)
            return nil
        }
        _ = ledger.begin(work)
        defer {
            ledger.end(work)
            writeGeneration &+= 1
            lane.leave(hold)
        }
        return await RepairLane.$ambient.withValue(hold) {
            await write(StoreWritePermit(hold))
        }
    }

    // MARK: Single moves

    /// Takes the lane for a single move, queued at user priority, so no pass
    /// writes while the move does. Pair with ``endMove(_:)``.
    ///
    /// A move a pass makes runs under that pass's hold (``RepairLane/ambient``)
    /// and takes no hold of its own: the returned hold is the pass's, and
    /// ending the move leaves the lane to the pass. Nil means the task was
    /// cancelled while it queued; a pass whose own hold was taken over as
    /// stale gets ``RepairLane/TakenOver`` instead of a place in line.
    func beginMove() async throws -> MoveHold? {
        // A pass whose hold was taken over must stop writing, not queue behind its replacement.
        if lane.ownHoldWasTakenOver { throw RepairLane.TakenOver() }
        if let own = lane.heldByCurrentTask {
            _ = ledger.begin(.itemMove)
            return MoveHold(hold: own, ownsLane: false)
        }
        guard let hold = await lane.enter(.itemMove, priority: .user) else { return nil }
        _ = ledger.begin(.itemMove)
        return MoveHold(hold: hold, ownsLane: true)
    }

    func endMove(_ move: MoveHold?) {
        guard let move, move.ownsLane else {
            if move != nil { ledger.end(.itemMove) }
            writeGeneration &+= 1
            return
        }
        leave(move.hold)
    }

    /// The lane a move writes under: its own, or the pass's that made it.
    struct MoveHold {
        let hold: RepairLane.Hold
        let ownsLane: Bool
    }

    // MARK: Work that stays outside the lane

    /// Marks unlaned work as running and reports any laned work still writing.
    /// Pair with ``end(_:)``.
    func begin(_ work: Work) {
        let run = ledger.begin(work)
        let others = run.overlapping.map(\.rawValue).joined(separator: ", ")
        Self.diagLog.debug(
            "\(work.rawValue): running for \(describe(run))" + (others.isEmpty ? "" : ", alongside \(others)")
        )
    }

    func end(_ work: Work) {
        // Ended outside the message: a log line that is switched off never evaluates its text.
        let ran = ledger.end(work)
        Self.diagLog.debug("\(work.rawValue): finished after \(ran)")
    }

    private func describe(_ run: RepairLedger.Run) -> String {
        "\(run.causeSummary) (\(run.requests) request(s), waited \(run.waited))"
    }
}
