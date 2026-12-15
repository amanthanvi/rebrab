//
//  SwitchProjectionTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Synchronization
import Testing
@testable import Thaw

/// A10: "Let apps change settings" in Privacy is only what the app reports. The settings process never reads or writes
/// the stored switch, shows no value before the app's first snapshot, and changes it only by asking the app (#414).
@MainActor
@Suite("The switch is only an app projection (A10)", .serialized, .scratchDefaults)
struct SwitchProjectionTests {
    typealias Link = ApprovalsSettingsLink

    private final nonisolated class SwitchWriteStore: UserDefaults {
        let switchWrites = Mutex(0)

        override func set(_ value: Any?, forKey key: String) {
            if key == Defaults.Key.settingsURIEnabled.rawValue { switchWrites.withLock { $0 += 1 } }
            super.set(value, forKey: key)
        }
    }

    private func withCountingStore(_ body: (SwitchWriteStore) throws -> Void) throws {
        let name = ScratchDefaults.name("SwitchProjection")
        let store = try #require(SwitchWriteStore(suiteName: name))
        let previous = Defaults.store
        Defaults.store = store
        defer {
            Defaults.store = previous
            ScratchDefaults.remove(name)
        }
        try body(store)
    }

    @Test("A detached pane shows no switch until a snapshot, then only the snapshot's value, and never writes it")
    func switchIsOnlyAnAppProjection() throws {
        try withCountingStore { store in
            Defaults.set(true, forKey: .settingsURIEnabled)
            let writes = store.switchWrites.withLock { $0 }
            let pipe = PrivacyPipe()
            let model = PrivacySettings(isDetached: true, remote: { pipe.remote })
            #expect(!model.hasSwitchProjection && !model.isSettingsURIEnabled, "no confirmed value before the first snapshot")
            model.loadInitialState()
            model.approvalEdits.reload()
            #expect(!model.hasSwitchProjection)
            #expect(store.switchWrites.withLock { $0 } == writes)
        }
    }

    @Test("A conflicting stored value never reaches the detached switch; a held edit changes nothing until the app answers")
    func detachedAdoptsOnlyTheApp() async throws {
        Defaults.set(true, forKey: .settingsURIEnabled)
        let pipe = PrivacyPipe()
        let model = PrivacySettings(isDetached: true, remote: { pipe.remote })
        model.approvalEdits.paneDidAppear()
        model.approvalEdits.sessionDidStart()
        #expect(await settingsLinkWait { pipe.lastID(named: Link.snapshot) != nil })
        try pipe.reply(to: Link.snapshot, with: Link.Snapshot(rows: [], isEnabled: false))
        #expect(await settingsLinkWait { model.approvalEdits.canEdit })
        #expect(model.hasSwitchProjection && !model.isSettingsURIEnabled, "the app's value, not the stored one")
        #expect(Defaults.bool(forKey: .settingsURIEnabled), "adopting a snapshot writes nothing back")
        model.loadInitialState()
        #expect(!model.isSettingsURIEnabled)

        model.setSwitch(true)
        #expect(await settingsLinkWait { pipe.edits == [.setSwitch(on: true)] })
        #expect(!model.isSettingsURIEnabled, "held until the app answers")
        try pipe.reply(to: Link.edit, with: Link.Outcome.committed(.init(rows: [], isEnabled: true)))
        #expect(await settingsLinkWait { model.isSettingsURIEnabled })
        #expect(Defaults.bool(forKey: .settingsURIEnabled), "the settings process wrote nothing")
    }

    @Test("In the app the pane's switch goes through the app transaction, and Reset's projection comes from the app")
    func inAppEditsRunTheTransaction() throws {
        try withCountingStore { store in
            Defaults.set(true, forKey: .settingsURIEnabled)
            let settings = AppSettings()
            let model = settings.privacy
            #expect(model.hasSwitchProjection && model.isSettingsURIEnabled)
            let writes = store.switchWrites.withLock { $0 }
            model.approvalEdits.paneDidAppear()
            model.setSwitch(false)
            #expect(!model.isSettingsURIEnabled && !Defaults.bool(forKey: .settingsURIEnabled))
            #expect(store.switchWrites.withLock { $0 } == writes + 1, "one write, the transaction's")

            try settings.resetAllowedApps(approvals: PrivacyStores().context())
            #expect(model.hasSwitchProjection && !model.isSettingsURIEnabled)
        }
    }

    @Test("The pane's switch asks the app and writes nothing itself")
    func toggleBindingAsksTheApp() async throws {
        Defaults.set(false, forKey: .settingsURIEnabled)
        let pipe = PrivacyPipe()
        let model = PrivacySettings(isDetached: true, remote: { pipe.remote })
        model.approvalEdits.paneDidAppear()
        model.approvalEdits.sessionDidStart()
        #expect(await settingsLinkWait { pipe.lastID(named: Link.snapshot) != nil })
        try pipe.reply(to: Link.snapshot, with: Link.Snapshot(rows: [], isEnabled: false))
        #expect(await settingsLinkWait { model.approvalEdits.canEdit })
        OtherAppsSection.switchBinding(model).wrappedValue = true
        #expect(await settingsLinkWait { pipe.edits == [.setSwitch(on: true)] })
        #expect(!model.isSettingsURIEnabled && !Defaults.bool(forKey: .settingsURIEnabled), "held until the app answers")
    }

    @Test("A Reset whose switch write fails shows the switch the app still reads, not a value of its own")
    func resetProjectionComesOnlyFromTheApp() throws {
        Defaults.set(true, forKey: .settingsURIEnabled)
        let stores = PrivacyStores()
        let settings = AppSettings()
        let failing = stores.context(write: { value, key in
            if key == .settingsURIEnabled { throw SwitchWriteFailed() }
            Defaults.set(value, forKey: key)
        })
        #expect(throws: AppSettings.ResetUnconfirmed()) { try settings.resetAllowedApps(approvals: failing) }
        #expect(Defaults.bool(forKey: .settingsURIEnabled))
        #expect(settings.privacy.hasSwitchProjection && settings.privacy.isSettingsURIEnabled, "the app's reading, on")
    }
}

/// A switch write that fails.
private struct SwitchWriteFailed: Error {}
