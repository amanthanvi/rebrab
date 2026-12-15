//
//  SettingsResetter+Approvals.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension AppSettings {
    /// Reset ran, but Privacy's part of it can't be confirmed: the person is told so instead of "Settings were reset".
    nonisolated struct ResetUnconfirmed: LocalizedError, Equatable {
        var errorDescription: String? {
            String(localized: "Settings reset couldn’t be confirmed. Refresh Privacy to see the current app approvals.")
        }
    }

    /// Privacy's share of a reset: the one revocation made before the reset's first write, checked after its last. It
    /// holds the approvals slot until `finish`, or until `releaseIfUnfinished` when the reset leaves before that.
    final class ApprovalsReset {
        let context: ApprovalsSettingsLink.Context
        let receipt: SettingsURIDeputyGrants.ClearReceipt
        let generationBefore: Int
        /// Every ordinary hold and watch, withdrawn with the revocation (#416).
        let withdrawal: PrivacyRegistrations.Withdrawal
        private var isFinished = false

        init(
            context: ApprovalsSettingsLink.Context,
            receipt: SettingsURIDeputyGrants.ClearReceipt,
            generationBefore: Int,
            withdrawal: PrivacyRegistrations.Withdrawal
        ) {
            self.context = context
            self.receipt = receipt
            self.generationBefore = generationBefore
            self.withdrawal = withdrawal
        }

        /// Gives the slot back when the reset left before `finish`, so a throw or an early return can't leave every
        /// Privacy action refused as busy until Rebrab quits. Nothing once `finish` has run.
        func releaseIfUnfinished() {
            guard !isFinished else { return }
            isFinished = true
            withdrawal.reconcile()
            context.transactions.end()
        }

        /// Checks what admission now reads and the clear, accepts the result, then lets the pane and the settings process
        /// read it, even when it isn't confirmed. Throws `ResetUnconfirmed` once that is published.
        func finish(_ privacy: PrivacySettings) throws {
            guard !isFinished else { return }
            isFinished = true
            withdrawal.reconcile()
            let confirmed = context.read() == ApprovalsSettingsLink.StoredApprovals(members: [], teams: [:], hashes: [:])
                && !context.isEnabled()
                && context.deputyGrants.holds(receipt)
                && context.consent.generation > generationBefore
                && !context.registrations.hasOwner(in: .allOrdinary)
            context.transactions.end()
            privacy.refreshWhitelist()
            context.publish()
            if !confirmed { throw ResetUnconfirmed() }
        }
    }

    /// Takes the approvals slot, ends Menu Bar Access on the store admission uses, resets the approval gate, withdraws
    /// every ordinary dialog, checks the clear and withdraws every ordinary hold and watch, all before Reset writes anything. Nil in a settings process, which
    /// never resets the app's approvals.
    func beginApprovalsReset(_ context: ApprovalsSettingsLink.Context) throws -> ApprovalsReset? {
        guard !privacy.isDetached else { return nil }
        guard context.transactions.begin() else { throw ApprovalsSettingsLink.EditError.busy }
        let generationBefore = context.consent.generation
        let before = context.deputyGrants.epoch
        let receipt = context.deputyGrants.clearWithReceipt(because: "settings were reset")
        context.gate.reset()
        context.consent.advance()
        guard receipt.epoch > before, context.deputyGrants.holds(receipt) else {
            context.transactions.end()
            privacy.refreshWhitelist()
            context.publish()
            throw ResetUnconfirmed()
        }
        // Before Reset's first write, as Off: every ordinary hold and watch goes (#416).
        let withdrawal = context.registrations.withdraw(.allOrdinary)
        return ApprovalsReset(context: context, receipt: receipt, generationBefore: generationBefore, withdrawal: withdrawal)
    }

    /// Turns rebrab:// links off and removes the approvals. The revocation came first (`beginApprovalsReset`).
    func resetAllowedAppKeys(
        _ context: ApprovalsSettingsLink.Context,
        remove: (Defaults.Key) -> Void = { Defaults.removeObject(forKey: $0) }
    ) {
        // A failed write shows in the readback that finishes the reset.
        try? context.write(false, .settingsURIEnabled)
        for key in Self.allowedAppKeys {
            remove(key)
        }
    }

    /// Resets the approvals alone, with their own revocation, checked as a whole reset's are.
    func resetAllowedApps(
        approvals context: ApprovalsSettingsLink.Context,
        remove: (Defaults.Key) -> Void = { Defaults.removeObject(forKey: $0) }
    ) throws {
        guard let reset = try beginApprovalsReset(context) else { return }
        defer { reset.releaseIfUnfinished() }
        resetAllowedAppKeys(context, remove: remove)
        try reset.finish(privacy)
    }
}
