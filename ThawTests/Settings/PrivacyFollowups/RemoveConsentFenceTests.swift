//
//  RemoveConsentFenceTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// A07: Remove withdraws only an ordinary dialog that would write the removed row, by admission's equality, before
/// Remove's first write. Another app's dialog is untouched (#414).
@MainActor
@Suite("Remove fences only the affected ordinary prompt (A07)", .serialized, .scratchDefaults)
struct RemoveConsentFenceTests {
    typealias Link = ApprovalsSettingsLink
    private let decomposed = "com.example.cafe\u{301}"
    private let compact = "com.example.caf\u{E9}"

    @Test("Removing an equivalent row withdraws a pin-mismatch prompt for it: no write and no route")
    func removeFencesOnlyTheAffectedOrdinaryPrompt() throws {
        for request in PrivacyRequests.registering {
            let stores = PrivacyStores()
            Defaults.set(true, forKey: .settingsURIEnabled)
            // The stored row is one spelling, pinned to another program; the sender uses the other spelling.
            SettingsURIHandler.addToWhitelist(bundleId: decomposed, teamIdentifier: "TEAMA00001")
            let sender = PrivacyRequests.sender(compact, team: "TEAMB00002", hash: nil)
            #expect(!SettingsURIHandler.isWhitelisted(sender: sender, builtInTrust: { _ in false }), "a pin mismatch asks")
            var firstWriteSawWithdrawal: Bool?
            var dialogWrites = 0
            let removeContext = stores.context(write: { value, key in
                if firstWriteSawWithdrawal == nil {
                    firstWriteSawWithdrawal = stores.consent.active.map { !stores.consent.isLive($0) }
                }
                Defaults.set(value, forKey: key)
            })
            let consent = stores.consentContext(write: { value, key in
                dialogWrites += 1
                Defaults.set(value, forKey: key)
            }) { _, shouldClose in
                _ = try? stores.commit(.remove(bundleID: decomposed), context: removeContext)
                #expect(shouldClose())
                return true
            }
            var dispatched = 0
            let admission = PrivacyRequests.admitAndDispatch(request, sender, stores: stores, consent: consent, dispatched: &dispatched)

            #expect(firstWriteSawWithdrawal == true, "withdrawn before Remove's first write")
            #expect(!admission.runs && dispatched == 0 && dialogWrites == 0)
            #expect(SettingsURIHandler.getWhitelist().isEmpty)
            #expect(SettingsURIHandler.loadIdentityMap(.settingsURISigningIdentities).isEmpty)
        }
    }

    @Test("An unrelated app's prompt survives the Remove and writes its pins; Remove keeps its gate reset")
    func unrelatedPromptSurvives() throws {
        for request in PrivacyRequests.registering {
            let stores = PrivacyStores()
            Defaults.set(true, forKey: .settingsURIEnabled)
            SettingsURIHandler.addToWhitelist(bundleId: decomposed, teamIdentifier: "TEAMA00001")
            let other = PrivacyRequests.sender("com.example.unrelated.\(UUID().uuidString)", team: "TEAMC00003", hash: nil)
            let refused = PrivacyRequests.sender("com.example.refused", team: "TEAMD00004", hash: nil)
            stores.recordDeny(for: refused)
            stores.clock.advance(by: .seconds(400))
            var dispatched = 0
            let admission = PrivacyRequests.admitAndDispatch(
                request, other, stores: stores,
                consent: stores.consentContext { _, shouldClose in
                    _ = try? stores.commit(.remove(bundleID: decomposed))
                    #expect(stores.gate.cooldownCount == 0, "#425's Remove still resets the gate")
                    #expect(!shouldClose())
                    return true
                },
                dispatched: &dispatched
            )
            #expect(admission.runs && dispatched == 1)
            // Each pass leaves its own unrelated app on the scratch list; only the removed row must be gone.
            let listed = SettingsURIHandler.getWhitelist()
            #expect(listed.contains(other.bundleIdentifier) && !listed.contains(decomposed))
            #expect(SettingsURIHandler.loadIdentityMap(.settingsURISigningIdentities)[other.bundleIdentifier] == "TEAMC00003")
        }
    }
}
