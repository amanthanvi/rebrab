//
//  MenuBarMechanism+PerApp.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControl
import MenuBarControlCore

/// Per-app hiding through trackedApplications (ADR 0014, Decision 3, Hide):
/// the journaled flips, worked out off the main thread, and the launch-time
/// replay of an earlier session's hides.
extension MenuBarMechanism {
    /// What one Per-app pass did, worked out off the main thread.
    nonisolated struct PerAppOutcome: Sendable {
        var hidden: Set<String> = []
        var untracked: Set<String> = []
        /// Apps the user changed in System Settings, left alone for the rest of the session.
        var leftAlone: Set<String> = []
        var failures: [String] = []
        /// The pass found Rebrab stood down or untrusted before writing anything.
        var stoodDown = false
        /// Trust dropped after one or more apps already wrote; partial effects and journal are preserved.
        var revokedMidPass = false
        var replayPlanChanged = false
        /// At least one switch write landed during this pass.
        var wroteAny = false
        var verifiedSwitch = false
        /// The container refused even after the bookmark was resolved again.
        var accessLapsed = false
        /// A replay pass read the tracked-applications list, so `absentFromList` is what that read showed.
        var readTrackedList = false
        /// Journaled apps the replay pass's read did not list (#442). Their entries stay; only whether they are owed changes.
        var absentFromList: Set<String> = []
    }

    /// Per-app: journaled isAllowed flips, off the main thread and under the
    /// cross-process lock for the whole pass, so a restore or a mode switch
    /// cannot interleave with it. Apps without an entry stay visible and are
    /// reported; there is no fallback to Standard.
    func applyPerApp(hide: Set<String>) async {
        guard standDownReason == nil, !leavingPerAppSignal.isRaised, isAccessibilityTrusted() else { return }
        let hide = TestingWriteScope.allowedHides(hide)
        let grant = grantState(.tracked)
        perAppFallbackLog.note(grant)
        guard grant.isUsableForWrites else {
            lastHidingError = Self.trackedGrantMissing
            return
        }
        let control = control
        let leftAlone = perAppLeftAlone
        let hideSequence = explicitHideSequence
        let shouldStop = perAppPassShouldStop
        let isTrusted = isAccessibilityTrusted
        let authorizeWrite = LiveAccessibilityTrust.makeUnderLockGuard(isTrusted: isTrusted)
        let ownerScope = journaledOwnerScope
        let outcome = await Task.detached(priority: .userInitiated) {
            Self.perAppPass(
                hide: hide,
                leftAlone: leftAlone,
                control: control,
                ownerScope: ownerScope,
                isStoodDown: shouldStop,
                isTrusted: isTrusted,
                authorizeBeforeWrite: authorizeWrite
            )
        }.value
        guard !outcome.stoodDown || outcome.revokedMidPass else { return }
        if outcome.accessLapsed { noteAccessLapsed(.tracked) }
        perAppHidden = outcome.hidden
        perAppUntracked = outcome.untracked
        publishExternalChangeOptOuts(outcome.leftAlone, passStartedAt: hideSequence)
        lastHidingError = outcome.failures.isEmpty ? nil : outcome.failures.joined(separator: "; ")
        noteJournalChanged()
    }

    func publishExternalChangeOptOuts(_ optOuts: Set<String>, passStartedAt sequence: UInt64) {
        perAppLeftAlone.formUnion(optOuts.filter { explicitHideRequests[$0, default: 0] <= sequence })
        perAppChangedExternally = perAppLeftAlone
    }

    /// One Per-app pass, holding the mechanism lock throughout (it is reentrant, so the stores take it again).
    /// isStoodDown and live Accessibility trust are checked at the lock and before each write (including bookmark
    /// reactivation retries): once trust drops nothing more is written, while any earlier partial effects survive.
    ///
    /// An app whose switch value changed outside Rebrab is left alone for the session.
    nonisolated static func perAppPass(
        hide: Set<String>,
        leftAlone: Set<String>,
        control: MenuBarController,
        ownerScope: TestingOwnerScope = .unrestricted,
        isStoodDown: @Sendable () -> Bool = { false },
        isTrusted: @Sendable () -> Bool = { true },
        authorizeBeforeWrite: (@Sendable () throws -> Void)? = nil
    ) -> PerAppOutcome {
        var outcome = PerAppOutcome(leftAlone: leftAlone)
        do {
            try control.journal.lock.withLock {
                guard Self.checkPassAuthorization(isStoodDown: isStoodDown, isTrusted: isTrusted, authorizeBeforeWrite: authorizeBeforeWrite) else {
                    outcome.stoodDown = true
                    return
                }
                let journal = try control.journal.load()
                let current = try control.withAccess(.tracked) { try control.allowance.read() }
                guard journal.tracked.isEmpty || !current.pairs.isEmpty else { throw WriteError.implausibleTrackedList }
                let external = journal.tracked.filter { bundleID, entry in
                    guard ownerScope.allows(bundleID) else { return false }
                    guard let value = current.isAllowed(bundleID: bundleID) else { return false }
                    return !entry.holdsRebrabValue(.bool(value))
                }.keys
                if !external.isEmpty {
                    guard Self.checkPassAuthorization(isStoodDown: isStoodDown, isTrusted: isTrusted, authorizeBeforeWrite: authorizeBeforeWrite) else {
                        outcome.stoodDown = true
                        return
                    }
                    try retireExternalTrackedChanges(external, control: control, outcome: &outcome)
                }
                hideAndShow(
                    hide: hide,
                    journal: journal,
                    control: control,
                    ownerScope: ownerScope,
                    outcome: &outcome,
                    isStoodDown: isStoodDown,
                    isTrusted: isTrusted,
                    authorizeBeforeWrite: authorizeBeforeWrite
                )
                let after = try control.journal.load()
                outcome.hidden = Set(after.tracked.filter { $0.value.unconfirmedWrite == nil && $0.value.lastWritten == .bool(false) }.keys)
            }
        } catch {
            if case PreferenceError.accessDenied = error { outcome.accessLapsed = true }
            outcome.failures.append("\(error)")
        }
        return outcome
    }

    /// Both replay and apply retire an external switch through the same opt-out.
    nonisolated static func retireExternalTrackedChanges(
        _ bundleIDs: some Collection<String>, control: MenuBarController, outcome: inout PerAppOutcome
    ) throws {
        outcome.leftAlone.formUnion(bundleIDs)
        try control.journal.update { $0.removeTracked(keys: bundleIDs) }
        outcome.wroteAny = true
    }

    private nonisolated static func checkPassAuthorization(
        isStoodDown: @Sendable () -> Bool,
        isTrusted: @Sendable () -> Bool,
        authorizeBeforeWrite: (@Sendable () throws -> Void)?
    ) -> Bool {
        guard !isStoodDown(), isTrusted() else { return false }
        do {
            try authorizeBeforeWrite?()
            return true
        } catch WriteError.unauthorized {
            return false
        } catch {
            return false
        }
    }

    private nonisolated static func hideAndShow(
        hide: Set<String>,
        journal: Journal,
        control: MenuBarController,
        ownerScope: TestingOwnerScope,
        outcome: inout PerAppOutcome,
        isStoodDown: @Sendable () -> Bool,
        isTrusted: @Sendable () -> Bool,
        authorizeBeforeWrite: (@Sendable () throws -> Void)?
    ) {
        let excluded = outcome.leftAlone
        // The show leg puts back what the journal says Rebrab hid: under a Debug write scope, only the scoped apps' entries.
        let ours = Set(journal.tracked.filter {
            ownerScope.allows($0.key)
                && ($0.value.lastWritten == .bool(false) || $0.value.unconfirmedWrite != nil || $0.value.isAtOriginal)
        }.keys).subtracting(excluded)
        let shouldContinue = applyPerAppSwitches(
            bundleIDs: hide.subtracting(excluded).sorted(),
            allowed: false,
            hiding: true,
            control: control,
            outcome: &outcome,
            isStoodDown: isStoodDown,
            isTrusted: isTrusted,
            authorizeBeforeWrite: authorizeBeforeWrite
        )
        guard shouldContinue else { return }
        // The show leg puts each entry's original back: an app that was off before Rebrab's first write (one that
        // rebrabctl showed) goes back off, which resolves its entry.
        let shown = ours.subtracting(hide)
        let originallyOff = shown.filter { journal.tracked[$0]?.original == .bool(false) }
        for (bundleIDs, allowed) in [(shown.subtracting(originallyOff), true), (originallyOff, false)] {
            let shouldContinue = applyPerAppSwitches(
                bundleIDs: bundleIDs.sorted(),
                allowed: allowed,
                hiding: false,
                control: control,
                outcome: &outcome,
                isStoodDown: isStoodDown,
                isTrusted: isTrusted,
                authorizeBeforeWrite: authorizeBeforeWrite
            )
            guard shouldContinue else { return }
        }
    }

    private nonisolated static func applyPerAppSwitches(
        bundleIDs: [String],
        allowed: Bool,
        hiding: Bool,
        control: MenuBarController,
        outcome: inout PerAppOutcome,
        isStoodDown: @Sendable () -> Bool,
        isTrusted: @Sendable () -> Bool,
        authorizeBeforeWrite: (@Sendable () throws -> Void)?
    ) -> Bool {
        for bundleID in bundleIDs {
            guard !isStoodDown() else {
                outcome.stoodDown = true
                return false
            }
            guard isTrusted() else {
                recordStopForRevoke(&outcome)
                return false
            }
            do {
                try applyPerAppSwitch(
                    bundleID: bundleID,
                    allowed: allowed,
                    control: control,
                    outcome: &outcome,
                    isStoodDown: isStoodDown,
                    isTrusted: isTrusted,
                    authorizeBeforeWrite: authorizeBeforeWrite
                )
            } catch WriteError.unauthorized {
                recordStopForRevoke(&outcome)
                return false
            } catch WriteError.implausibleTrackedList {
                outcome.failures.append(WriteError.implausibleTrackedList.description)
                return false
            } catch TrackedApplications.CodecError.notTracked(_) where hiding {
                outcome.untracked.insert(bundleID)
            } catch {
                if case PreferenceError.accessDenied = error { outcome.accessLapsed = true }
                outcome.failures.append("\(bundleID): \(error)")
            }
        }
        return true
    }

    private nonisolated static func applyPerAppSwitch(
        bundleID: String,
        allowed: Bool,
        control: MenuBarController,
        outcome: inout PerAppOutcome,
        isStoodDown: @Sendable () -> Bool,
        isTrusted: @Sendable () -> Bool,
        authorizeBeforeWrite: (@Sendable () throws -> Void)?
    ) throws {
        do {
            let result = try control.withAccess(.tracked, authorizeBeforeRetry: authorizeBeforeWrite) {
                try control.allowance.setAllowed(
                    allowed,
                    bundleID: bundleID,
                    respectingExternalChanges: true,
                    authorizeBeforeWrite: authorizeBeforeWrite
                )
            }
            if result.changed { outcome.wroteAny = true }
        } catch WriteError.externalTrackedChange {
            guard checkPassAuthorization(isStoodDown: isStoodDown, isTrusted: isTrusted, authorizeBeforeWrite: authorizeBeforeWrite) else {
                throw WriteError.unauthorized("Tracked-app cleanup lost authorization")
            }
            try retireExternalTrackedChanges([bundleID], control: control, outcome: &outcome)
        }
    }

    private nonisolated static func recordStopForRevoke(_ outcome: inout PerAppOutcome) {
        outcome.stoodDown = true
        if outcome.wroteAny {
            outcome.revokedMidPass = true
        }
    }

    static let trackedGrantMissing = String(
        localized: "Per-app hiding needs access to Control Center's app list (“group.com.apple.controlcenter.plist”)."
    )
}
