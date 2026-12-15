//
//  DeputyWithdrawalTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// A03: a Menu Bar Access dialog the person answers after a Privacy action ended access is withdrawn: its answer, Allow
/// or Deny, counts as unanswered, and nothing is granted or run. MB-REV-016b's order still holds around it: Zen before
/// the dialog, the dialog, Zen after it, the answer, the epoch, the grant (#415).
@MainActor
@Suite("A deputy answer racing a withdrawal settles unanswered (A03)", .serialized, .scratchDefaults)
struct DeputyWithdrawalTests {
    typealias Link = ApprovalsSettingsLink

    /// The four actions that end Menu Bar Access while a dialog waits.
    private static let actions: [(String, @MainActor (PrivacyStores) throws -> Void)] = [
        ("Off", { try $0.commit(.setSwitch(on: false)) }),
        ("End", { try $0.commit(.endAccess) }),
        ("Remove", { try $0.commit(.remove(bundleID: "com.example.listed")) }),
        ("Reset", { try AppSettings().resetAllowedApps(approvals: $0.context()) }),
    ]

    @Test("Allow or Deny given after Off, End, Remove or Reset is unanswered, with no grant and no route", arguments: [true, false])
    func deputyButtonRacingWithdrawalSettlesUnanswered(_ allow: Bool) throws {
        for (name, action) in Self.actions {
            for request in PrivacyRequests.deputyRoutes {
                let stores = PrivacyStores()
                Defaults.set(true, forKey: .settingsURIEnabled)
                SettingsURIHandler.addToWhitelist(bundleId: "com.example.listed", teamIdentifier: "TEAMA00001")
                let stranger = PrivacyRequests.stranger()
                var shown = 0
                let consent = stores.consentContext { _, shouldClose in
                    shown += 1
                    #expect(!shouldClose())
                    try? action(stores)
                    #expect(shouldClose(), "\(name) withdraws the dialog while it is up")
                    return allow
                }
                var dispatched = 0
                let admission = PrivacyRequests.admitAndDispatch(request, stranger, stores: stores, consent: consent, dispatched: &dispatched)

                #expect(shown == 1)
                #expect(admission.stopCode == .clearedWhileAsking, "\(name), allow \(allow)")
                #expect(dispatched == 0, "\(name): no route ran, a dump included")
                #expect(stores.grants.count == 0)
                #expect(stores.gate.cooldownCount == 0, "\(name): an unanswered dialog sets no cooldown")
                #expect(stores.gate.refusalsInARow == 1, "\(name): recorded unanswered, not as the person's Allow")
                #expect(stores.gate.evaluate(sender: stranger) == .refuse(.tooSoon), "\(name): the end is recorded")
            }
        }
    }

    @Test("The post-ask epoch check refuses an Allow given after a real clear, even past the dialog's own settlement")
    func postAskEpochCheckStands() throws {
        let stores = PrivacyStores()
        let stranger = PrivacyRequests.stranger()
        for request in PrivacyRequests.deputyRoutes {
            var dispatched = 0
            let admission = SettingsURIHandler.admitAndDispatch(
                request, identity: stranger, builtInTrust: { _ in false }, isZenModeActive: { false }
            ) { _ in
                SettingsURIHandler.admit(
                    forDispatch: request, identity: stranger, builtInTrust: { _ in false }, ownBundleID: PrivacyRequests.own,
                    deputyGrants: stores.grants,
                    askDeputy: { _, _ in
                        // The supported injected ask: no dialog settlement, only K's check after it.
                        _ = try? stores.commit(.endAccess)
                        return true
                    }
                )
            } dispatch: { _ in dispatched += 1 }
            #expect(admission.stopCode == .clearedWhileAsking)
            #expect(dispatched == 0 && stores.grants.count == 0)
        }
    }

    @Test("Zen still decides first after the dialog; a withdrawal alone stops as cleared; a real Deny keeps its cooldown")
    func zenAndEpochKeepTheirOrder() throws {
        // Zen begins and End runs while the dialog is up: Zen's stop, as MB-REV-016b ordered it.
        var zen = false
        let both = PrivacyStores()
        var dispatched = 0
        let zenAndEnd = PrivacyRequests.admitAndDispatch(
            PrivacyRequests.activate, PrivacyRequests.stranger(), stores: both,
            consent: both.consentContext { _, _ in
                zen = true
                _ = try? both.commit(.endAccess)
                return true
            },
            isZenModeActive: { zen }, dispatched: &dispatched
        )
        #expect(zenAndEnd.stopCode == .zenActive)

        // Zen alone: Zen's stop, and the Allow (not withdrawn) still records as the person's.
        zen = false
        let zenOnly = PrivacyStores()
        let zenAlone = PrivacyRequests.admitAndDispatch(
            PrivacyRequests.activate, PrivacyRequests.stranger(), stores: zenOnly,
            consent: zenOnly.consentContext { _, _ in
                zen = true
                return true
            },
            isZenModeActive: { zen }, dispatched: &dispatched
        )
        #expect(zenAlone.stopCode == .zenActive && zenOnly.grants.count == 0)

        // A genuine Deny with nothing withdrawn: the person's, with its cooldown.
        zen = false
        let deny = PrivacyStores()
        let stranger = PrivacyRequests.stranger()
        let denied = PrivacyRequests.admitAndDispatch(
            PrivacyRequests.listItems, stranger, stores: deny,
            consent: deny.consentContext { _, _ in false }, dispatched: &dispatched
        )
        #expect(denied.stopCode == .menuBarAccessRefused)
        #expect(deny.gate.cooldownCount == 1)
        #expect(dispatched == 0)
    }

    @Test("SET-021's Intent dialog still voids an answer given across a clear")
    func intentDialogStillSettles() throws {
        let stores = PrivacyStores()
        let session = try #require(SettingsURIApprovalGate.ownAuditSession)
        let gate = SettingsURIApprovalGateTests.gate(stores.clock, session: session)
        let allowed = IntentDeputy.ask(gate: gate, grants: stores.grants, session: .open, isZenModeActive: { false }) { _, _, shouldClose in
            _ = try? stores.commit(.endAccess)
            #expect(shouldClose())
            return .allow
        }
        #expect(!allowed)
        #expect(gate.cooldownCount == 0)
    }

    /// Admits a dump through the handoff and returns the deputy it was handed.
    private func admittedDump(_ stores: PrivacyStores) throws -> DeputyAdmission {
        let stranger = PrivacyRequests.stranger()
        var handed: DeputyAdmission?
        let admission = SettingsURIHandler.admitAndDispatch(
            PrivacyRequests.dump, identity: stranger, builtInTrust: { _ in false }, isZenModeActive: { false }
        ) { _ in
            SettingsURIHandler.admit(
                forDispatch: PrivacyRequests.dump, identity: stranger, builtInTrust: { _ in false }, ownBundleID: PrivacyRequests.own,
                deputyGrants: stores.grants, askDeputy: { _, _ in true }
            )
        } dispatch: { handed = $0 }
        #expect(admission.runs)
        return try #require(handed)
    }

    @Test("A dump admitted before End checks its deputy again and does no work; one still standing runs")
    func dumpChecksItsDeputyBeforeWork() throws {
        let stores = PrivacyStores()
        let ended = try admittedDump(stores)
        try stores.commit(.endAccess)
        var worked = 0
        AppDelegate.runDumpItems(deputy: ended) { worked += 1 }
        #expect(worked == 0, "no dump written after End")
        let standing = try admittedDump(stores)
        AppDelegate.runDumpItems(deputy: standing) { worked += 1 }
        #expect(worked == 1)
    }
}
