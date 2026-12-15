//
//  ReorderLoopGatesTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-076. A reorder that keeps answering itself is stopped by two guards: the move circuit breaker, which
/// counts store writes and failed verifications in a short window, and the automatic write budget, which counts
/// writing passes. These drive a loop through each and pin the numbers by value, not by constant, so a
/// threshold changed in either place fails here.
@MainActor
@Suite("A looping reorder is stopped by both guards")
struct ReorderLoopGatesTests {
    // MARK: The circuit breaker, through the apply gate

    private func applyRequest(reason: LayoutChangeReason, breakerOpen: Bool) -> SectionOrderApplyGate.Request {
        .init(
            isCancelled: false,
            controllerRevealedSection: nil,
            revealedSection: nil,
            circuitBreakerOpen: breakerOpen,
            reason: reason,
            arrangementIsManual: false,
            isExplicitLayoutEdit: false,
            nativeMenuBarDeferred: false,
            isWithinSettleWindow: false,
            repairAfterRestriction: false,
            applicationMenuWrapsPastNotch: { nil },
            isConvergenceBudgetExhausted: { false },
            prefersPositionWrites: true
        )
    }

    @Test("An automatic loop that writes every pass is refused after 31 writes")
    func storeWriteLoopTrips() {
        let breaker = MoveCircuitBreaker()
        var writes = 0
        for _ in 0 ..< 1000 {
            guard SectionOrderApplyGate.firstRejection(applyRequest(reason: .driftCorrection, breakerOpen: breaker.isOpen)) == nil else { break }
            breaker.note(.storeWrite)
            writes += 1
        }
        #expect(writes == 31)
        #expect(breaker.isOpen)
        #expect(SectionOrderApplyGate.firstRejection(applyRequest(reason: .driftCorrection, breakerOpen: true)) == .circuitBreakerOpen)
    }

    @Test("A loop of failed verifications is refused after 9")
    func failureLoopTrips() {
        let breaker = MoveCircuitBreaker()
        var failures = 0
        for _ in 0 ..< 1000 {
            guard SectionOrderApplyGate.firstRejection(applyRequest(reason: .externalChange, breakerOpen: breaker.isOpen)) != .circuitBreakerOpen else { break }
            breaker.note(.failedVerification)
            failures += 1
        }
        #expect(failures == 9)
    }

    @Test("30 writes and 8 failures are within the limits; neither trips alone")
    func belowTheLimits() {
        let breaker = MoveCircuitBreaker()
        for _ in 0 ..< 30 { breaker.note(.storeWrite) }
        for _ in 0 ..< 8 { breaker.note(.failedVerification) }
        #expect(!breaker.isOpen)
    }

    @Test("While the breaker is open, the user's own reorder and an authored edit still go through")
    func userGetsThrough() {
        for reason in [LayoutChangeReason.userReorder, .profileApply, .settingChange] {
            #expect(SectionOrderApplyGate.firstRejection(applyRequest(reason: reason, breakerOpen: true)) == nil)
        }
        let breaker = MoveCircuitBreaker()
        for _ in 0 ..< 31 { breaker.note(.storeWrite) }
        #expect(breaker.isOpen)
        breaker.noteUserOverride()
        #expect(!breaker.isOpen)
    }

    @Test("The breaker's window, cooldown and ceiling are the numbers the row promises")
    func breakerNumbers() {
        #expect(MoveCircuitBreaker.window == .seconds(10))
        #expect(MoveCircuitBreaker.initialCooldown == .seconds(60))
        #expect(MoveCircuitBreaker.maximumCooldown == .seconds(600))
        #expect(MoveCircuitBreaker.backoffResetInterval == .seconds(300))
    }

    // MARK: The write budget, through the orchestrator

    private func writingPass(_ repairs: RepairOrchestrator, _ work: RepairOrchestrator.Work = .postRestrictionRepair) async -> Bool {
        guard let hold = await repairs.enter(work) else { return false }
        StoreWriteAudit.note(StoreWritePermit(hold), write: "test")
        repairs.leave(hold)
        return true
    }

    @Test("Automatic passes that each write run five times, then are turned away")
    func budgetLoopPauses() async {
        let repairs = RepairOrchestrator()
        var ran = 0
        for _ in 0 ..< 1000 {
            guard await writingPass(repairs) else { break }
            ran += 1
        }
        #expect(ran == 5)
        #expect(await repairs.enter(.structuralNormalization) == nil)
    }

    @Test("Four writing passes in the window stay within budget; the fifth pauses")
    func budgetCounts() {
        var budget = AutomaticWriteBudget()
        let start = ContinuousClock.now
        for second in 0 ..< 4 {
            let tripped = budget.noteWritingPass(at: start + .seconds(second))
            #expect(!tripped)
        }
        #expect(budget.allowsAutomaticWrites(at: start + .seconds(5)))
        let fifth = budget.noteWritingPass(at: start + .seconds(5))
        #expect(fifth)
        #expect(!budget.allowsAutomaticWrites(at: start + .seconds(6)))
    }

    @Test("The pause lasts 60 seconds")
    func pauseLength() {
        var budget = AutomaticWriteBudget()
        let start = ContinuousClock.now
        for second in 0 ... 4 { budget.noteWritingPass(at: start + .seconds(second)) }
        #expect(!budget.allowsAutomaticWrites(at: start + .seconds(63)))
        #expect(budget.allowsAutomaticWrites(at: start + .seconds(64)))
    }

    @Test("Passes more than 30 seconds apart never add up")
    func windowLength() {
        var budget = AutomaticWriteBudget()
        let start = ContinuousClock.now
        for pass in 0 ..< 50 {
            let tripped = budget.noteWritingPass(at: start + .seconds(pass * 31))
            #expect(!tripped)
        }
        #expect(budget.allowsAutomaticWrites(at: start + .seconds(50 * 31)))
    }

    @Test("A loop slower than one pass every 7.5 seconds is not stopped, since it can't dance")
    func slowLoopIsNotPaused() {
        var budget = AutomaticWriteBudget()
        let start = ContinuousClock.now
        for pass in 0 ..< 100 {
            let tripped = budget.noteWritingPass(at: start + .seconds(pass * 8))
            #expect(!tripped)
        }
    }

    @Test("The budget's own numbers are the ones the row promises")
    func budgetNumbers() {
        #expect(AutomaticWriteBudget.limit == 4)
        #expect(AutomaticWriteBudget.window == .seconds(30))
        #expect(AutomaticWriteBudget.pause == .seconds(60))
    }
}
