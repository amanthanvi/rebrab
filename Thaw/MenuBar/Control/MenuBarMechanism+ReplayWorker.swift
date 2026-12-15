//
//  MenuBarMechanism+ReplayWorker.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControl
import MenuBarControlCore

nonisolated enum LeftoverReplayRefusal: Error {
    case planChanged
    case stoodDown
}

extension MenuBarMechanism {
    /// Checks live trust, mode, and plan before each switch write. The store verifies and records the write
    /// even if the plan changes during it. A superseded pass keeps the verified entry for the next plan.
    nonisolated static func replayPass(
        keeping kept: Set<String>,
        applyProtectedPlan: Bool = false,
        control: MenuBarController,
        ownerScope: TestingOwnerScope = .unrestricted,
        isStoodDown: @Sendable () -> Bool = { false },
        isTrusted: @Sendable () -> Bool = { true },
        authorizeBeforeWrite: (@Sendable () throws -> Void)? = nil,
        planIsCurrent: @Sendable () -> Bool = { true }
    ) -> PerAppOutcome {
        var outcome = PerAppOutcome()
        do {
            try control.journal.lock.withLock {
                try checkReplayAuthorization(isStoodDown: isStoodDown, isTrusted: isTrusted, authorize: authorizeBeforeWrite)
                let leftover = try control.journal.load().tracked
                let current = try control.withAccess(.tracked) { try control.allowance.read() }
                guard leftover.isEmpty || !current.pairs.isEmpty else { throw WriteError.implausibleTrackedList }
                outcome.readTrackedList = true
                for (bundleID, entry) in Self.replayable(leftover, in: ownerScope) {
                    guard let value = current.isAllowed(bundleID: bundleID) else {
                        outcome.absentFromList.insert(bundleID)
                        continue
                    }
                    let protected = kept.contains(bundleID)
                    if protected, !value, entry.unconfirmedWrite == nil, !entry.isAtOriginal,
                       entry.holdsRebrabValue(.bool(value)) { continue }
                    try checkReplayAuthorization(isStoodDown: isStoodDown, isTrusted: isTrusted, authorize: authorizeBeforeWrite)
                    try replayTrackedSwitch(
                        bundleID: bundleID,
                        entry: entry,
                        observed: value,
                        target: protected ? (!applyProtectedPlan && value) : nil,
                        control: control,
                        authorize: authorizeBeforeWrite,
                        planIsCurrent: planIsCurrent,
                        outcome: &outcome
                    )
                    guard planIsCurrent() else { throw LeftoverReplayRefusal.planChanged }
                }
            }
        } catch WriteError.unauthorized {
            outcome.revokedMidPass = true
        } catch LeftoverReplayRefusal.planChanged {
            outcome.replayPlanChanged = true
        } catch LeftoverReplayRefusal.stoodDown {
            outcome.stoodDown = true
        } catch PreferenceError.accessDenied {
            outcome.accessLapsed = true
        } catch {
            outcome.failures.append("\(error)")
        }
        return outcome
    }

    /// The journaled entries a pass may replay, in order. A journaled app outside a Debug write scope is the real app's: its
    /// switch and its entry stay as they are.
    private nonisolated static func replayable(
        _ leftover: [String: JournalEntry], in ownerScope: TestingOwnerScope
    ) -> [(key: String, value: JournalEntry)] {
        leftover.filter { ownerScope.allows($0.key) }.sorted { $0.key < $1.key }
    }

    /// Trust, stand-down, a plan change, access refusal and an empty list stop the whole pass; anything else
    /// belongs to the one app being replayed.
    private nonisolated static func endsReplayPass(_ error: any Error) -> Bool {
        switch error {
        case is LeftoverReplayRefusal, WriteError.unauthorized, WriteError.implausibleTrackedList, PreferenceError.accessDenied: true
        default: false
        }
    }

    private nonisolated static func checkReplayAuthorization(
        isStoodDown: @Sendable () -> Bool,
        isTrusted: @Sendable () -> Bool,
        authorize: (@Sendable () throws -> Void)?
    ) throws {
        guard !isStoodDown() else { throw LeftoverReplayRefusal.stoodDown }
        guard isTrusted() else { throw WriteError.unauthorized("Accessibility access was revoked") }
        try authorize?()
    }

    private nonisolated static func replayTrackedSwitch(
        bundleID: String,
        entry: JournalEntry,
        observed: Bool,
        target: Bool?,
        control: MenuBarController,
        authorize: (@Sendable () throws -> Void)?,
        planIsCurrent: () -> Bool,
        outcome: inout PerAppOutcome
    ) throws {
        if !entry.holdsRebrabValue(.bool(observed)) {
            try authorize?()
            try retireExternalTrackedChanges([bundleID], control: control, outcome: &outcome)
            return
        }
        guard case .bool(let original)? = entry.original else { return }
        do {
            let change = try control.withAccess(.tracked, authorizeBeforeRetry: authorize) {
                try control.allowance.setAllowed(
                    target ?? original,
                    bundleID: bundleID,
                    respectingExternalChanges: true,
                    authorizeBeforeWrite: authorize,
                    canResolve: planIsCurrent
                )
            }
            outcome.wroteAny = outcome.wroteAny || change.changed
            outcome.verifiedSwitch = true
        } catch WriteError.externalTrackedChange {
            try authorize?()
            try retireExternalTrackedChanges([bundleID], control: control, outcome: &outcome)
        } catch TrackedApplications.CodecError.notTracked {
            // The app disappeared after the pass read it. Keep its entry for a later read.
        } catch where !endsReplayPass(error) {
            // One app's failure (a malformed pair, an unverified write) leaves the other apps to replay.
            outcome.failures.append("\(bundleID): \(error)")
        }
    }
}
