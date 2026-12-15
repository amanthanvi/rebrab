//
//  PrivacyReadbackTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Synchronization
import Testing
@testable import Thaw

/// A02: a Privacy action reports success only when the clear on the store admission uses still stands and what admission
/// reads matches, checked before its first write and again once its writes and their observers are done (#414, #415).
@MainActor
@Suite("Privacy success requires the issuing store and effective readback (A02)", .serialized, .scratchDefaults)
struct PrivacyReadbackTests {
    typealias Link = ApprovalsSettingsLink

    private func encoded(_ edit: Link.Edit) throws -> Data {
        try #require(SettingsLinkPayload.encode(edit))
    }

    @Test("The detached handler and the in-app pane both end access on the store they were given")
    func bothEntriesUseTheIssuingStore() throws {
        let detached = PrivacyStores()
        let decoy = SettingsURIDeputyGrants()
        let sender = PrivacyRequests.sender("com.example.held")
        detached.grants.give(sender, .press)
        decoy.give(sender, .press)
        let run = try #require(Link.app(gate: detached.gate, deputyGrants: detached.grants).immediateRequests[Link.edit])
        let reply = try run(encoded(.endAccess))
        #expect(SettingsLinkPayload.decode(Link.Outcome.self, from: reply) == .committed(.init(rows: [], isEnabled: false)))
        #expect(detached.grants.epoch == 1 && detached.grants.count == 0)
        #expect(decoy.allows(sender, .press), "a store admission doesn't use is left alone")

        let inApp = PrivacyStores()
        inApp.grants.giveIntents(.read)
        let model = PrivacySettings(isDetached: false, gate: inApp.gate, deputyGrants: inApp.grants)
        model.approvalEdits.paneDidAppear()
        #expect(model.approvalEdits.end())
        #expect(inApp.grants.epoch == 1 && inApp.grants.intentsCount == 0)
        #expect(model.approvalEdits.banner == .accessEnded)
    }

    @Test("A torn mirror found before the first write leaves every preference unwritten and reports uncertainty")
    func tornMirrorBeforeTheFirstWrite() throws {
        let stores = PrivacyStores()
        Defaults.set(true, forKey: .settingsURIEnabled)
        stores.grants.giveIntents(.read)
        stores.grants.mirrorFaultForTesting = 42
        var writes = 0
        let context = stores.context(write: { value, key in
            writes += 1
            Defaults.set(value, forKey: key)
        })

        #expect(try stores.commit(.setSwitch(on: false), context: context) == .unconfirmed)
        #expect(writes == 0 && Defaults.bool(forKey: .settingsURIEnabled))
        #expect(stores.grants.epoch == 1 && stores.grants.intentsCount == 0, "what was ended stays ended")

        // Reset's own revocation is checked the same way, before Reset removes anything.
        SettingsURIHandler.addToWhitelist(bundleId: "com.example.kept", teamIdentifier: "TEAMA00001")
        let settings = AppSettings()
        #expect(throws: AppSettings.ResetUnconfirmed()) {
            try settings.resetAllowedApps(approvals: context)
        }
        #expect(SettingsURIHandler.getWhitelist() == ["com.example.kept"] && Defaults.bool(forKey: .settingsURIEnabled))
        #expect(!stores.transactions.isBusy)
    }

    @Test("A fault found after the writes and their observers leaves the action unconfirmed and the revocation in place")
    func finalVerificationFaults() throws {
        let sender = PrivacyRequests.sender("com.example.late", team: "TEAMA00001")
        let faults: [(String, @MainActor (PrivacyStores) -> Void)] = [
            ("torn mirror", { $0.grants.setMirrorForTesting(99) }),
            ("a sender grant", { $0.grants.give(sender, .press) }),
            ("an Intent grant", { $0.grants.giveIntents(.read) }),
            ("the switch back on", { _ in Defaults.set(true, forKey: .settingsURIEnabled) }),
        ]
        for (name, fault) in faults {
            let stores = PrivacyStores()
            Defaults.set(true, forKey: .settingsURIEnabled)
            let context = stores.context(write: { value, key in
                Defaults.set(value, forKey: key)
                fault(stores)
            })
            #expect(try stores.commit(.setSwitch(on: false), context: context) == .unconfirmed, "\(name)")
            #expect(stores.grants.epoch == 1, "\(name): the clear stands")
            #expect(!stores.transactions.isBusy, "\(name)")
        }
    }

    @Test("Reset revokes once before its first write; a final fault fails it once, after every group ran")
    func resetVerifiesAfterItsLastWrite() throws {
        let stores = PrivacyStores()
        Defaults.set(true, forKey: .settingsURIEnabled)
        SettingsURIHandler.addToWhitelist(bundleId: "com.example.reset", teamIdentifier: "TEAMA00001")
        stores.grants.giveIntents(.read)
        Defaults.set(true, forKey: .rememberSearchQuery)
        let zoom = EpochAtFirstWrite(grants: stores.grants)
        var published = 0
        let faulty = stores.context(
            read: { Link.StoredApprovals(members: ["com.example.stray"], teams: [:], hashes: [:]) },
            publish: { published += 1 }
        )
        let settings = AppSettings()

        #expect(throws: AppSettings.ResetUnconfirmed()) {
            try settings.resetAllSettingsToDefaults(zoomDefaults: zoom.defaults, approvals: faulty)
        }
        #expect(zoom.epochs == [1], "the prelude ran once, before Reset's first write")
        #expect(stores.grants.epoch == 1 && stores.grants.intentsCount == 0)
        #expect(SettingsURIHandler.getWhitelist().isEmpty && !Defaults.bool(forKey: .settingsURIEnabled))
        #expect(!Defaults.bool(forKey: .rememberSearchQuery), "the other groups ran")
        #expect(published == 1 && !stores.transactions.isBusy)

        // The same reset, confirmed.
        let clean = PrivacyStores()
        try settings.resetAllSettingsToDefaults(zoomDefaults: zoom.defaults, approvals: clean.context())
        #expect(clean.grants.epoch == 1 && clean.consent.generation == 1)
    }

    @Test("Troubleshooting says Reset couldn't be confirmed, once, instead of saying it reset; a confirmed reset says so once")
    func toolsReportsResetOnce() async throws {
        var fault = true
        let harness = ToolsResetHarness {
            if fault { throw AppSettings.ResetUnconfirmed() }
        }
        var said: [String] = []
        await #expect(throws: AppSettings.ResetUnconfirmed()) {
            try await harness.performer.perform(.run(.resetSettings)) { if case let .message(text) = $0 { said.append(text) } }
        }
        #expect(said.isEmpty)

        let failed = try harness.requestReset { true }
        #expect(await settingsLinkWait { harness.sent.count == 1 })
        #expect(harness.sent == [ToolsTaskAnswer(request: failed, event: .failed(AppSettings.ResetUnconfirmed().localizedDescription))])

        fault = false
        harness.sent.removeAll()
        let confirmed = try harness.requestReset { true }
        #expect(await settingsLinkWait { harness.sent.count == 2 })
        #expect(harness.sent == [
            ToolsTaskAnswer(request: confirmed, event: .message(String(localized: "Settings were reset to defaults."))),
            ToolsTaskAnswer(request: confirmed, event: .finished),
        ])
    }

    @Test("An action started from a write's observer is refused as busy, with no effect; the outer action confirms")
    func reentrantActionsAreRefusedBusy() throws {
        let stores = PrivacyStores()
        Defaults.set(true, forKey: .settingsURIEnabled)
        SettingsURIHandler.addToWhitelist(bundleId: "com.example.stays", teamIdentifier: "TEAMA00001")
        let settings = AppSettings()
        var nested: [String] = []
        // The nested actions share the transaction slot and run once, on the first outer write.
        var attempted = false
        let nestedContext = stores.context()
        let context = stores.context(write: { value, key in
            Defaults.set(value, forKey: key)
            guard !attempted else { return }
            attempted = true
            do {
                _ = try Link.commit(.remove(bundleID: "com.example.stays"), context: nestedContext)
                nested.append("edit ran")
            } catch Link.EditError.busy {
                nested.append("edit busy")
            } catch {
                nested.append("edit \(error)")
            }
            do {
                try settings.resetAllowedApps(approvals: nestedContext)
                nested.append("reset ran")
            } catch Link.EditError.busy {
                nested.append("reset busy")
            } catch {
                nested.append("reset \(error)")
            }
        })

        #expect(try stores.commit(.setSwitch(on: false), context: context) == .committed(.init(
            rows: [.init(bundleID: "com.example.stays", pin: .team("TEAMA00001"))], isEnabled: false
        )))
        #expect(nested == ["edit busy", "reset busy"])
        #expect(stores.grants.epoch == 1 && SettingsURIHandler.getWhitelist() == ["com.example.stays"])

        // The in-app pane's own submit hits the same slot.
        let paneContext = FixtureState(stores.context())
        let coordinator = PrivacyApprovalsCoordinator(
            isDetached: false,
            editInApp: { try Link.editInApp($0, context: paneContext.value) },
            readInApp: { Link.appSnapshot(context: paneContext.value) },
            install: { _ in }
        )
        var inner = true
        paneContext.value.write = { [weak coordinator] value, key in
            Defaults.set(value, forKey: key)
            if inner {
                inner = false
                let coordinator = try #require(coordinator)
                #expect(!coordinator.end())
                #expect(coordinator.errorMessage == Link.EditError.busy.localizedDescription)
            }
        }
        coordinator.paneDidAppear()
        #expect(coordinator.submit(.setSwitch(on: true)))
        #expect(!inner, "the pane's write attempted a nested End")
        #expect(stores.grants.epoch == 1, "the nested End never cleared")

        // A whole Reset's own writes are the outer action too.
        var resetNested: [String] = []
        let resetContext = stores.context(write: { value, key in
            Defaults.set(value, forKey: key)
            do {
                _ = try Link.commit(.endAccess, context: stores.context())
                resetNested.append("ran")
            } catch Link.EditError.busy {
                resetNested.append("busy")
            } catch {
                resetNested.append("\(error)")
            }
        })
        try settings.resetAllSettingsToDefaults(zoomDefaults: EpochAtFirstWrite(grants: stores.grants).defaults, approvals: resetContext)
        #expect(resetNested == ["busy"])
    }

    @Test("What publication triggers is a later action: it runs, and can't change the answer already accepted")
    func publicationIsAfterAcceptance() throws {
        let stores = PrivacyStores()
        Defaults.set(true, forKey: .settingsURIEnabled)
        var later: Link.Outcome?
        var publishes = 0
        @MainActor func publish() {
            publishes += 1
            guard publishes == 1 else { return }
            later = try? stores.commit(.setSwitch(on: true), context: stores.context(publish: publish))
        }

        let outcome = try stores.commit(.setSwitch(on: false), context: stores.context(publish: publish))

        #expect(outcome == .committed(.init(rows: [], isEnabled: false)), "accepted before anything observed it")
        #expect(later == .committed(.init(rows: [], isEnabled: true)), "the observer's action was not refused as busy")
        #expect(Defaults.bool(forKey: .settingsURIEnabled))
    }

    @Test("A reset that leaves before finishing gives the approvals slot back; a finished one never ends another's")
    func resetSlotIsReleasedIfUnfinished() throws {
        let stores = PrivacyStores()
        let settings = AppSettings()
        let context = stores.context()
        let left = try #require(try settings.beginApprovalsReset(context))
        #expect(!stores.transactions.begin(), "the reset holds the slot")
        left.releaseIfUnfinished()
        #expect(stores.transactions.begin(), "given back")
        stores.transactions.end()

        let finished = try #require(try settings.beginApprovalsReset(context))
        settings.resetAllowedAppKeys(context)
        try finished.finish(settings.privacy)
        #expect(stores.transactions.begin(), "another action takes the slot")
        finished.releaseIfUnfinished()
        #expect(!stores.transactions.begin(), "the finished reset left it alone")
        stores.transactions.end()
    }

    @Test("A write that fails after the app acted answers the settings process unconfirmed, not with an error")
    func detachedUncertainEditIsUnconfirmed() throws {
        let stores = PrivacyStores()
        Defaults.set(true, forKey: .settingsURIEnabled)
        SettingsURIHandler.addToWhitelist(bundleId: "com.example.row", teamIdentifier: "TEAMA00001")
        let feature = Link.app(context: stores.context(write: { _, _ in throw WriteRefused() }))
        let handle = try #require(feature.immediateRequests[Link.edit])
        let payload = try #require(SettingsLinkPayload.encode(Link.Edit.remove(bundleID: "com.example.row")))
        let data = try handle(payload)
        #expect(SettingsLinkPayload.decode(Link.Outcome.self, from: data) == .unconfirmed)
        #expect(stores.transactions.begin(), "the slot was given back")
        stores.transactions.end()
    }
}

/// Zoom defaults that record the deputy epoch at Reset's first write, which is `resetGeneral`'s zoom write.
@MainActor
final class EpochAtFirstWrite {
    final class Store: UserDefaults {
        nonisolated(unsafe) var onSet: (() -> Void)?
        override func set(_ value: Any?, forKey key: String) {
            onSet?()
            super.set(value, forKey: key)
        }

        override func removeObject(forKey key: String) {
            onSet?()
            super.removeObject(forKey: key)
        }
    }

    private(set) var epochs: [Int] = []
    let defaults: Store

    init(grants: SettingsURIDeputyGrants) {
        let name = ScratchDefaults.name("ResetZoom")
        defaults = Store(suiteName: name) ?? Store()
        defaults.onSet = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.epochs.isEmpty else { return }
                self.epochs.append(grants.epoch)
            }
        }
    }
}

/// A preference write that fails.
private struct WriteRefused: Error {}
