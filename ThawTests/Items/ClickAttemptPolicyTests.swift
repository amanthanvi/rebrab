//
//  ClickAttemptPolicyTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Testing
@testable import Thaw

@MainActor
@Suite("A click gives each owner a fair number of attempts and reaches it one way")
struct ClickAttemptPolicyTests {
    private typealias AfterFailure = ClickAttemptPolicy.AfterFailure

    private static func rethrown(recordingOwner: Bool) -> AfterFailure {
        AfterFailure(retries: false, recordsUnresponsiveOwner: recordingOwner, reportsCannotComplete: false)
    }

    private static let cannotComplete = AfterFailure(
        retries: false, recordsUnresponsiveOwner: false, reportsCannotComplete: true
    )

    // MARK: Attempt budget

    @Test("A responsive owner gets every attempt the caller allows")
    func responsiveOwnerGetsTheCallersBudget() {
        #expect(ClickAttemptPolicy.attemptBudget(ownerUnresponsive: false, maxAttempts: 3) == 3)
        #expect(ClickAttemptPolicy.attemptBudget(ownerUnresponsive: false, maxAttempts: 1) == 1)
    }

    @Test("An owner known to ignore synthetic events gets one attempt, however many are allowed")
    func unresponsiveOwnerGetsOneAttempt() {
        #expect(ClickAttemptPolicy.attemptBudget(ownerUnresponsive: true, maxAttempts: 3) == 1)
        #expect(ClickAttemptPolicy.attemptBudget(ownerUnresponsive: true, maxAttempts: 10) == 1)
    }

    @Test("A caller asking for no attempts, or a negative number, still gets one")
    func budgetIsNeverBelowOne() {
        #expect(ClickAttemptPolicy.attemptBudget(ownerUnresponsive: false, maxAttempts: 0) == 1)
        #expect(ClickAttemptPolicy.attemptBudget(ownerUnresponsive: false, maxAttempts: -4) == 1)
    }

    // MARK: Order

    @Test("A plain left click goes first unless a press is known to open the item")
    func theOrderFollowsWhatOpenedTheItem() {
        func order(_ method: ConcealedItemOpenMethod?) -> ClickAttemptPolicy.Order {
            ClickAttemptPolicy.order(button: .left, modifiers: [], onAnotherDisplay: false, method: method)
        }
        #expect([nil, .revealAndClick, .showMenuInPlace].allSatisfy { order($0) == .clickThenPress })
        #expect([.pressInPlace, .revealAndPress].allSatisfy { order($0) == .pressThenClick })
    }

    @Test("A right click, a click with modifiers and a click on another display's bar are never a press",
          arguments: [nil] + ConcealedItemOpenMethod.allCases.map(Optional.some))
    func onlyAPlainLeftClickMayBeAPress(method: ConcealedItemOpenMethod?) {
        #expect(ClickAttemptPolicy.order(button: .right, modifiers: [], onAnotherDisplay: false, method: method) == .clickOnly)
        #expect(ClickAttemptPolicy.order(button: .left, modifiers: .option, onAnotherDisplay: false, method: method) == .clickOnly)
        #expect(ClickAttemptPolicy.order(button: .left, modifiers: [], onAnotherDisplay: true, method: method) == .clickOnly)
    }

    @Test("A press stands in only for a click that sent nothing")
    func aPressStandsInOnlyForAnUnsentClick() {
        typealias EventError = MenuBarItemManager.EventError
        let item = ClickActsOnceTests.item()
        #expect(EventError.cannotComplete.sentNothing)
        #expect(EventError.missingItemBounds(item).sentNothing)
        #expect(EventError.eventOperationTimeout(item).sentNothing)
        #expect(EventError.identityUnverified(item).sentNothing)
        // Authorization can end after the click was sent.
        #expect(!EventError.authorizationRevoked.sentNothing)
        #expect(!EventError.clickSubmittedAcknowledgmentLost(item).sentNothing)
    }

    // MARK: After a failed attempt

    @Test("An attempt that is not the last is retried, whatever the failure was")
    func earlierFailuresAreRetried() {
        let failures: [ClickAttemptPolicy.AttemptFailure] = [
            .event(indicatesUnresponsiveOwner: true),
            .event(indicatesUnresponsiveOwner: false),
            .other,
        ]
        for failure in failures {
            #expect(ClickAttemptPolicy.afterFailure(attempt: 1, budget: 3, failure: failure) == .retry)
            #expect(ClickAttemptPolicy.afterFailure(attempt: 2, budget: 3, failure: failure) == .retry)
        }
    }

    @Test("The last attempt's silent-owner failure is rethrown and marks the owner")
    func lastSilentOwnerFailureIsRecorded() {
        #expect(
            ClickAttemptPolicy.afterFailure(
                attempt: 3, budget: 3, failure: .event(indicatesUnresponsiveOwner: true)
            ) == Self.rethrown(recordingOwner: true)
        )
    }

    @Test("The last attempt's other event failure is rethrown without marking the owner")
    func lastUnrelatedEventFailureIsNotRecorded() {
        #expect(
            ClickAttemptPolicy.afterFailure(
                attempt: 3, budget: 3, failure: .event(indicatesUnresponsiveOwner: false)
            ) == Self.rethrown(recordingOwner: false)
        )
    }

    @Test("The last attempt's non-event failure is reported as the catch-all")
    func lastOtherFailureIsCannotComplete() {
        #expect(ClickAttemptPolicy.afterFailure(attempt: 3, budget: 3, failure: .other) == Self.cannotComplete)
    }

    @Test("With a budget of one, the first failure is already the last")
    func singleAttemptBudgetFailsAtOnce() {
        #expect(
            ClickAttemptPolicy.afterFailure(
                attempt: 1, budget: 1, failure: .event(indicatesUnresponsiveOwner: true)
            ) == Self.rethrown(recordingOwner: true)
        )
    }
}
