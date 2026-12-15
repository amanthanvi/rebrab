//
//  DefaultConsentBindingTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// A05: both URL admission overloads and List Menu Bar Items ask through the gate, grants, ordinary attempt owner and
/// session they were given, with only the OS dialog replaced, so a clear of exactly those stores withdraws the dialog
/// (#414, §2.1).
@MainActor
@Suite("Default consent runners use the injected stores (A05)", .serialized, .scratchDefaults)
struct DefaultConsentBindingTests {
    private let appState = AppState()

    init() {
        var cache = MenuBarItemCache(displayID: listingDisplay)
        cache[.visible] = [listingTile("a", x: 100)]
        appState.itemManager.itemCache = cache
    }

    @Test("Both URL overloads ask about a menu bar route through the injected gate and grants", arguments: [false, true])
    func urlOverloadsBindTheDeputyDialog(_ convenience: Bool) {
        for clearsInjected in [true, false] {
            let stores = PrivacyStores()
            let decoy = SettingsURIDeputyGrants()
            let stranger = PrivacyRequests.stranger()
            var up: [Bool] = []
            let consent = stores.consentContext { _, _ in
                up.append(stores.gate.isDialogUp)
                (clearsInjected ? stores.grants : decoy).clear(because: "test")
                return true
            }
            let ran: Bool
            if convenience {
                ran = SettingsURIHandler.admit(
                    PrivacyRequests.activate, identity: stranger, builtInTrust: { _ in false }, ownBundleID: PrivacyRequests.own,
                    deputyGrants: stores.grants, consent: consent
                ) == .run
            } else {
                ran = SettingsURIHandler.admit(
                    forDispatch: PrivacyRequests.activate, identity: stranger, builtInTrust: { _ in false },
                    ownBundleID: PrivacyRequests.own, deputyGrants: stores.grants, consent: consent
                ).runs
            }
            #expect(up == [true], "the injected gate held the dialog")
            if clearsInjected {
                #expect(!ran)
                #expect(stores.gate.refusalsInARow == 1 && stores.gate.cooldownCount == 0, "withdrawn: unanswered")
            } else {
                #expect(ran, "a decoy clear leaves the dialog eligible")
                #expect(stores.gate.refusalsInARow == 0, "the person's Allow")
                #expect(stores.grants.allows(stranger, .press))
            }
        }
    }

    @Test("Both URL overloads ask about a settings route through the injected gate and ordinary attempt owner", arguments: [false, true])
    func urlOverloadsBindTheOrdinaryDialog(_ convenience: Bool) throws {
        let key = try #require(SettingsURIHandler.keyTable.first { $0.value.isBoolean && $0.value.isWritable }?.key)
        let set = SettingsURIRequest(route: .set(key: key, value: "true", displayUUID: nil))
        for withdrawsInjected in [true, false] {
            let stores = PrivacyStores()
            let decoy = SettingsURIOrdinaryConsent()
            let stranger = PrivacyRequests.stranger()
            let consent = stores.consentContext(isEnabled: { true }) { _, _ in
                (withdrawsInjected ? stores.consent : decoy).advance()
                return true
            }
            let ran: Bool
            if convenience {
                ran = SettingsURIHandler.admit(
                    set, identity: stranger, builtInTrust: { _ in false }, ownBundleID: PrivacyRequests.own, consent: consent
                ) == .run
            } else {
                ran = SettingsURIHandler.admit(
                    forDispatch: set, identity: stranger, builtInTrust: { _ in false }, ownBundleID: PrivacyRequests.own, consent: consent
                ).runs
            }
            #expect(ran == !withdrawsInjected)
            #expect(SettingsURIHandler.getWhitelist().contains(stranger.bundleIdentifier) == !withdrawsInjected)
            #expect(stores.gate.refusalsInARow == (withdrawsInjected ? 1 : 0))
            #expect(stores.consent.active == nil, "the slot is given back")
        }
    }

    @Test("List Menu Bar Items asks through the gate, grants and session it admits with")
    func listIntentBindsItsDialog() throws {
        let session = try #require(SettingsURIApprovalGate.ownAuditSession)
        // An injected clear, an injected session loss, then a decoy store's clear.
        for change in ["clear", "lock", "decoy clear"] {
            let stores = PrivacyStores()
            let gate = SettingsURIApprovalGateTests.gate(stores.clock, session: session)
            let decoy = SettingsURIDeputyGrants()
            var locked = false
            let live = IntentDeputy.Session(isLocked: { locked }, isOnConsole: { true })
            var runs = 0
            let watchdog = Self.closeAnyModal(after: 3)
            defer { watchdog.invalidate() }
            let listed: [MenuBarItemEntity]? = try ThawIntentError.$trustOverride.withValue(true) {
                try withIntentAppStateNow(appState) { () throws -> [MenuBarItemEntity]? in
                    do {
                        return try ListMenuBarItemsIntent.list(only: nil, gate: gate, grants: stores.grants, session: live, run: { _, _, shouldClose in
                            runs += 1
                            #expect(gate.isDialogUp)
                            switch change {
                            case "clear": stores.grants.clear(because: "test")
                            case "lock": locked = true
                            default: decoy.clear(because: "test")
                            }
                            let withdrawn = shouldClose()
                            locked = false
                            return withdrawn ? .withdrawn : .allow
                        })
                    } catch ThawIntentError.allowAtTheMac {
                        return nil
                    }
                }
            }
            #expect(runs == 1, "\(change): the stand-in runner was the dialog")
            #expect((listed == nil) == !change.hasPrefix("decoy"), "\(change)")
            #expect(stores.grants.allowsIntents(.read) == change.hasPrefix("decoy"), "\(change)")
        }
    }

    /// Closes any modal still up after seconds, so a mutant that shows a real dialog fails instead of waiting.
    private static func closeAnyModal(after seconds: TimeInterval) -> Timer {
        let timer = Timer(timeInterval: seconds, repeats: false) { _ in
            MainActor.assumeIsolated {
                if NSApp.modalWindow != nil { NSApp.abortModal() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
}
