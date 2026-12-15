//
//  OrdinaryWriteFenceTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Combine
import Foundation
import Testing
@testable import Thaw

/// A08: an ordinary Allow keeps its attempt through each write and the route handoff, and each step checks it first: a
/// write's observer, or the list notice's, can turn the switch off or remove the row in between (#414, §2.2).
@MainActor
@Suite("Ordinary consent is fenced at finish, each write and dispatch (A08)", .serialized, .scratchDefaults)
struct OrdinaryWriteFenceTests {
    typealias Link = ApprovalsSettingsLink

    /// Where the interleaved action runs: right after one of the approval's writes, or from the list notice.
    enum Stage: String, CaseIterable {
        case afterMembership, afterTeam, afterHash, afterNotice
    }

    private static func key(for stage: Stage) -> Defaults.Key? {
        switch stage {
        case .afterMembership: .settingsURIWhitelist
        case .afterTeam: .settingsURISigningIdentities
        case .afterHash: .settingsURICodeHashes
        case .afterNotice: nil
        }
    }

    @Test("Off or the row's Remove after any write, or from the notice, stops the later writes and the route",
          arguments: Stage.allCases, [true, false])
    func ordinaryConsentIsFencedAtFinishWriteAndDispatch(_ stage: Stage, _ off: Bool) throws {
        for request in PrivacyRequests.registering {
            let stores = PrivacyStores()
            Defaults.set(true, forKey: .settingsURIEnabled)
            let stranger = PrivacyRequests.stranger()
            var written: [Defaults.Key] = []
            var interleaved = false
            let interleave: @MainActor () -> Void = {
                guard !interleaved else { return }
                interleaved = true
                _ = try? stores.commit(off ? .setSwitch(on: false) : .remove(bundleID: stranger.bundleIdentifier))
            }
            let consent = stores.consentContext(write: { value, key in
                written.append(key)
                Defaults.set(value, forKey: key)
                if key == Self.key(for: stage) { interleave() }
            }) { _, _ in true }
            var notices = 0
            let notice = SettingsURIHandler.settingsChangeNotificationCenter
                .publisher(for: .settingsURIWhitelistDidChange)
                .sink { _ in
                    notices += 1
                    if stage == .afterNotice, !written.isEmpty { interleave() }
                }
            defer { notice.cancel() }
            var dispatched = 0
            let admission = PrivacyRequests.admitAndDispatch(request, stranger, stores: stores, consent: consent, dispatched: &dispatched)

            let expected: [Defaults.Key] = switch stage {
            case .afterMembership: [.settingsURIWhitelist]
            case .afterTeam: [.settingsURIWhitelist, .settingsURISigningIdentities]
            case .afterHash, .afterNotice: [.settingsURIWhitelist, .settingsURISigningIdentities, .settingsURICodeHashes]
            }
            #expect(interleaved, "\(stage) \(request.route)")
            #expect(written == expected, "\(stage): no write after the withdrawal")
            // The interleaved action's own notice, and the approval's only when it came before the withdrawal.
            #expect(notices == (stage == .afterNotice ? 2 : 1), "\(stage): no notice after the withdrawal")
            #expect(!admission.runs && dispatched == 0, "\(stage) \(request.route)")
            #expect(stores.consent.active == nil)
        }
    }

    @Test("A request refused while the dialog is up leaves the accepted attempt; End or another app's Remove leave it eligible")
    func unrelatedChangesKeepTheAttempt() throws {
        for request in PrivacyRequests.registering {
            let stores = PrivacyStores()
            Defaults.set(true, forKey: .settingsURIEnabled)
            SettingsURIHandler.addToWhitelist(bundleId: "com.example.other", teamIdentifier: "TEAMA00001")
            let stranger = PrivacyRequests.stranger()
            var nested = 0
            var dispatched = 0
            // Its own count: the outer call holds `dispatched` for its whole run.
            var secondDispatched = 0
            let consent = stores.consentContext(write: { value, key in
                Defaults.set(value, forKey: key)
                if key == .settingsURIWhitelist {
                    _ = try? stores.commit(.endAccess)
                    _ = try? stores.commit(.remove(bundleID: "com.example.other"))
                }
            }) { _, shouldClose in
                // A second request while the dialog is up is turned away by the gate, before the slot.
                let second = PrivacyRequests.admitAndDispatch(
                    request, PrivacyRequests.stranger("second"), stores: stores,
                    consent: stores.consentContext { _, _ in
                        nested += 1
                        return true
                    },
                    dispatched: &secondDispatched
                )
                #expect(!second.runs && nested == 0 && secondDispatched == 0)
                #expect(!shouldClose())
                return true
            }
            let admission = PrivacyRequests.admitAndDispatch(request, stranger, stores: stores, consent: consent, dispatched: &dispatched)
            #expect(admission.runs && dispatched == 1)
            #expect(SettingsURIHandler.isWhitelisted(sender: stranger, builtInTrust: { _ in false }))
        }
    }

    @Test("A shadowed pin write leaves the approval saved but registers nothing; a plain setting still runs")
    func shadowedPinRegistersNothing() throws {
        let key = try #require(SettingsURIHandler.keyTable.first { $0.value.isBoolean && $0.value.isWritable }?.key)
        let set = SettingsURIRequest(route: .set(key: key, value: "true", displayUUID: nil))
        for request in PrivacyRequests.registering + [set] {
            let stores = PrivacyStores()
            Defaults.set(true, forKey: .settingsURIEnabled)
            let stranger = PrivacyRequests.stranger()
            let consent = stores.consentContext(write: { value, key in
                // Another writer keeps the hash map: the approval's pin never takes effect.
                if key != .settingsURICodeHashes { Defaults.set(value, forKey: key) }
            }) { _, _ in true }
            var dispatched = 0
            let admission = PrivacyRequests.admitAndDispatch(request, stranger, stores: stores, consent: consent, dispatched: &dispatched)
            let registers = request.registersOrdinaryHold
            #expect(SettingsURIHandler.getWhitelist().contains(stranger.bundleIdentifier))
            #expect(admission.runs == !registers && dispatched == (registers ? 0 : 1), "\(request.route)")
        }
    }
}
