//
//  TriggersManagerTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
import ThawModuleTestSupport
@testable import TriggersCore

@MainActor
@Suite("Triggers manager")
struct TriggersManagerTests {
    private func trigger(app: String = "test.editor", target: String = "test.helper:Item") -> Trigger {
        Trigger(condition: .appRunning(.init(bundleID: app, name: app)), actions: [.showItems([.init(id: target, name: target)])])
    }

    private func withManager(_ body: (TriggersManager, UserDefaults, FakeSources, RecordedOutputs, ManualClock) throws -> Void) throws {
        let suite = ScratchSuites.name("TriggersManagerTests")
        let store = try #require(UserDefaults(suiteName: suite))
        defer { ScratchSuites.remove(suite) }
        let manager = TriggersManager(store: store, now: { Date(timeIntervalSince1970: 1_800_000_000) })
        let sources = FakeSources()
        let outputs = RecordedOutputs()
        let clock = ManualClock()
        defer { manager.stop() }
        try body(manager, store, sources, outputs, clock)
    }

    private func start(_ manager: TriggersManager, _ sources: FakeSources, _ outputs: RecordedOutputs, _ clock: ManualClock) {
        manager.start(sources: sources, outputs: outputs.outputs, clock: clock.triggerClock)
    }

    @Test("Triggers persist; running state and holds do not")
    func persistence() throws {
        try withManager { manager, store, sources, outputs, clock in
            let saved = trigger()
            #expect(manager.save(saved))
            start(manager, sources, outputs, clock)
            sources.change { $0.runningApps = ["test.editor"] }
            #expect(outputs.events == ["+test.helper:Item"])
            let restored = TriggersManager(store: store)
            #expect(restored.triggers == [saved])
            #expect(restored.canEdit)
            #expect(restored.statuses.isEmpty)
        }
    }

    @Test("Sources run only the kinds enabled triggers need, and the clock wakes only at the next change")
    func sourceNeeds() throws {
        try withManager { manager, _, sources, outputs, clock in
            start(manager, sources, outputs, clock)
            #expect(sources.configured.isEmpty, "Nothing is needed, so nothing starts")
            manager.save(trigger())
            #expect(sources.configured.last?.kinds == [.apps])
            let schedule = Trigger(
                condition: .schedule(.init(startMinute: 540, endMinute: 1020)),
                actions: [.showHiddenSection]
            )
            manager.save(schedule)
            #expect(sources.configured.last?.nextClockChange != nil)
            manager.setEnabled(false, id: schedule.id)
            #expect(sources.configured.last?.nextClockChange == nil)
            manager.setEnabled(false, id: manager.triggers[0].id)
            #expect(sources.configured.last == SourceNeeds())
        }
    }

    @Test("A permission is requested when a trigger that needs it is saved, once, and never for one that doesn't")
    func permissionRequests() throws {
        try withManager { manager, _, sources, outputs, clock in
            start(manager, sources, outputs, clock)
            manager.save(trigger())
            manager.save(Trigger(condition: .batteryLevel(.init()), actions: [.showHiddenSection]))
            #expect(sources.requested.isEmpty)
            let wifi = Trigger(condition: .wifi(.init(kind: .connectedTo, networks: ["Home"])), actions: [.showHiddenSection])
            manager.save(wifi)
            #expect(sources.requested == [.location])
            #expect(manager.statuses[wifi.id] == .needsPermission(.location, .notDetermined))
            sources.change { $0.permissions[.location] = .denied }
            manager.save(wifi)
            #expect(sources.requested == [.location], "A denied permission isn't asked for again")
            #expect(manager.statuses[wifi.id] == .needsPermission(.location, .denied))
            sources.change { $0.permissions[.location] = .granted; $0.wifi = .connected(ssid: "Home") }
            #expect(manager.statuses[wifi.id] == .active)
        }
    }

    @Test("A disabled trigger asks for nothing")
    func disabledAsksForNothing() throws {
        try withManager { manager, _, sources, outputs, clock in
            start(manager, sources, outputs, clock)
            var focus = Trigger(condition: .focus(.init()), actions: [.showHiddenSection])
            focus.isEnabled = false
            manager.save(focus)
            #expect(sources.requested.isEmpty)
            manager.setEnabled(true, id: focus.id)
            #expect(sources.requested == [.focus])
        }
    }

    @Test("Invalid edits leave the saved triggers untouched")
    func invalid() throws {
        try withManager { manager, store, _, _, _ in
            let original = trigger()
            manager.save(original)
            let before = store.data(forKey: TriggerStore.storageKey)
            var bad = original
            bad.actions = []
            #expect(!manager.save(bad))
            bad = original
            bad.condition = .batteryLevel(.init(percent: 0))
            #expect(!manager.save(bad))
            bad = original
            bad.actions.append(.switchProfile(profileID: .test(1), name: "A", restorePrevious: true))
            bad.actions.append(.switchProfile(profileID: .test(2), name: "B", restorePrevious: true))
            #expect(!manager.save(bad), "Two profiles at once would fight each other")
            bad = original
            bad.delaySeconds = 9999
            #expect(!manager.save(bad))
            #expect(manager.triggers == [original])
            #expect(store.data(forKey: TriggerStore.storageKey) == before)
            #expect(manager.errorMessage != nil)
        }
    }

    @Test("The list order is the priority and can be changed")
    func reordering() throws {
        try withManager { manager, _, _, _, _ in
            let a = trigger(app: "a"), b = trigger(app: "b"), c = trigger(app: "c")
            [a, b, c].forEach { manager.save($0) }
            manager.move(fromOffsets: [2], toOffset: 0)
            #expect(manager.triggers.map(\.id) == [c.id, a.id, b.id])
            manager.move(fromOffsets: [0], toOffset: 3)
            #expect(manager.triggers.map(\.id) == [a.id, b.id, c.id])
        }
    }

    // MARK: Migration

    private func legacyData(_ rules: [AppRunningTrigger]) throws -> Data {
        struct Saved: Encodable { var version = 1; var rules: [AppRunningTrigger] }
        return try JSONEncoder().encode(Saved(rules: rules))
    }

    @Test("A saved app-running rule becomes a trigger that shows the same items while the app runs")
    func migration() throws {
        try withManager { _, store, sources, outputs, clock in
            let rule = AppRunningTrigger(
                appBundleID: "test.editor", appName: "Editor",
                targets: [.init(id: "test.helper:Item", name: "Item")], isEnabled: false
            )
            store.set(try legacyData([rule]), forKey: TriggerStore.legacyStorageKey)
            let manager = TriggersManager(store: store)
            defer { manager.stop() }
            #expect(manager.canEdit)
            #expect(manager.triggers == [rule.trigger])
            #expect(manager.triggers[0].id == rule.id)
            #expect(manager.triggers[0].condition == .appRunning(.init(bundleID: "test.editor", name: "Editor")))
            #expect(manager.triggers[0].actions == [.showItems([.init(id: "test.helper:Item", name: "Item")])])
            #expect(!manager.triggers[0].isEnabled)
            #expect(store.data(forKey: TriggerStore.storageKey) != nil, "Moved once, so the next launch reads the new key")
            #expect(store.data(forKey: TriggerStore.legacyStorageKey) != nil, "The old data stays until a reset")

            manager.setEnabled(true, id: rule.id)
            manager.start(sources: sources, outputs: outputs.outputs, clock: clock.triggerClock)
            sources.change { $0.runningApps = ["test.editor"] }
            #expect(outputs.events == ["+test.helper:Item"])
            sources.change { $0.runningApps = [] }
            clock.advance(by: 2)
            #expect(outputs.events == ["+test.helper:Item", "-test.helper:Item"])
        }
    }

    @Test("Once moved, later edits to the new triggers are not undone by the old key")
    func migrationHappensOnce() throws {
        try withManager { _, store, _, _, _ in
            let rule = AppRunningTrigger(appBundleID: "a", appName: "A", targets: [.init(id: "a:1", name: "One")])
            store.set(try legacyData([rule]), forKey: TriggerStore.legacyStorageKey)
            let first = TriggersManager(store: store)
            first.remove(id: rule.id)
            #expect(TriggersManager(store: store).triggers.isEmpty)
        }
    }

    @Test("Unreadable or future data is preserved until an explicit reset", arguments: [
        Data("not json".utf8), Data(#"{"version":3,"triggers":[]}"#.utf8),
    ])
    func unreadableData(data: Data) throws {
        try withManager { _, store, _, _, _ in
            store.set(data, forKey: TriggerStore.storageKey)
            let manager = TriggersManager(store: store)
            #expect(!manager.canEdit)
            #expect(manager.errorMessage == nil, "The window shows its own section, so no alert as well")
            #expect(!manager.save(trigger()))
            manager.remove(id: UUID())
            #expect(store.data(forKey: TriggerStore.storageKey) == data)
            manager.reset()
            #expect(manager.canEdit)
            #expect(manager.save(trigger()))
        }
    }

    @Test("Unreadable old rules are preserved too, and the new key isn't written over them")
    func unreadableLegacy() throws {
        try withManager { _, store, _, _, _ in
            let data = Data(#"{"version":1,"rules":[{"id":"nope"}]}"#.utf8)
            store.set(data, forKey: TriggerStore.legacyStorageKey)
            let manager = TriggersManager(store: store)
            #expect(!manager.canEdit)
            #expect(store.object(forKey: TriggerStore.storageKey) == nil)
            #expect(store.data(forKey: TriggerStore.legacyStorageKey) == data)
        }
    }

    @Test("Unexpected stored types are preserved rather than replaced")
    func unexpectedStoredType() throws {
        try withManager { _, store, _, _, _ in
            store.set("old or damaged value", forKey: TriggerStore.storageKey)
            let manager = TriggersManager(store: store)
            #expect(!manager.canEdit)
            #expect(!manager.save(trigger()))
            #expect(store.string(forKey: TriggerStore.storageKey) == "old or damaged value")
        }
    }

    @Test("Reset releases holds, removes both keys and leaves the rest")
    func reset() throws {
        try withManager { manager, store, sources, outputs, clock in
            store.set(true, forKey: "unrelated")
            store.set(try legacyData([]), forKey: TriggerStore.legacyStorageKey)
            manager.save(trigger())
            start(manager, sources, outputs, clock)
            sources.change { $0.runningApps = ["test.editor"] }
            manager.reset()
            #expect(outputs.events == ["+test.helper:Item", "-test.helper:Item"])
            #expect(manager.triggers.isEmpty)
            #expect(store.object(forKey: TriggerStore.storageKey) == nil)
            #expect(store.object(forKey: TriggerStore.legacyStorageKey) == nil)
            #expect(store.bool(forKey: "unrelated"))
            #expect(TriggersManager(store: store).triggers.isEmpty)
        }
    }

    // MARK: Import from Rebrab's own settings

    @Test("A reset after importing the old triggers stays reset after a relaunch")
    func resetSurvivesRelaunch() throws {
        let hostSuite = ScratchSuites.name("TriggersManagerTests.host")
        let host = try #require(UserDefaults(suiteName: hostSuite))
        defer { ScratchSuites.remove(hostSuite) }
        host.set(Data("not json".utf8), forKey: TriggerStore.legacyStorageKey)
        try withManager { _, store, _, _, _ in
            TriggerStore.importFromThaw(into: store, hostDefaults: host)
            let imported = TriggersManager(store: store)
            #expect(!imported.canEdit)
            imported.reset()
            TriggerStore.importFromThaw(into: store, hostDefaults: host)
            #expect(store.object(forKey: TriggerStore.legacyStorageKey) == nil)
            #expect(TriggersManager(store: store).canEdit)
        }
    }

    @Test("A launch that can't read Rebrab's settings still imports them on a later one")
    func importWaitsForReadableHost() throws {
        let hostSuite = ScratchSuites.name("TriggersManagerTests.host")
        let host = try #require(UserDefaults(suiteName: hostSuite))
        defer { ScratchSuites.remove(hostSuite) }
        let rule = AppRunningTrigger(appBundleID: "a", appName: "A", targets: [.init(id: "a:1", name: "One")])
        host.set(try legacyData([rule]), forKey: TriggerStore.legacyStorageKey)
        try withManager { _, store, _, _, _ in
            TriggerStore.importFromThaw(into: store, hostDefaults: nil)
            TriggerStore.importFromThaw(into: store, hostDefaults: host)
            #expect(TriggersManager(store: store).triggers == [rule.trigger])
        }
    }

    @Test("Importing never replaces triggers the module already has")
    func importKeepsOwnTriggers() throws {
        let hostSuite = ScratchSuites.name("TriggersManagerTests.host")
        let host = try #require(UserDefaults(suiteName: hostSuite))
        defer { ScratchSuites.remove(hostSuite) }
        host.set(try legacyData([AppRunningTrigger(appBundleID: "a", appName: "A", targets: [.init(id: "a:1", name: "One")])]),
                 forKey: TriggerStore.legacyStorageKey)
        try withManager { manager, store, _, _, _ in
            let own = trigger()
            manager.save(own)
            TriggerStore.importFromThaw(into: store, hostDefaults: host)
            #expect(TriggersManager(store: store).triggers == [own])
        }
    }

    @Test("The profile switch to undo survives a restart of the module")
    func sessionSurvivesRestart() throws {
        try withManager { manager, store, sources, outputs, clock in
            let owner = UUID.test(1)
            let work = Trigger(
                id: owner, condition: .batteryLevel(.init()),
                actions: [.switchProfile(profileID: .test(20), name: "Work", restorePrevious: true)]
            )
            manager.save(work)
            manager.start(sources: sources, outputs: outputs.outputs, clock: clock.triggerClock, awaitsProfileReport: true)
            manager.observedProfile(.test(10))
            sources.change { $0.battery = .present(level: 10, source: .battery, isCharging: false) }
            #expect(outputs.events == ["profile 1400"])
            manager.observedProfile(.test(20))
            // The module quits without undoing it, as when Rebrab wasn't running.
            manager.stop(restoringProfile: false)
            #expect(TriggerStore(store: store).loadSession()?.restoreTo == .test(10))

            let again = TriggersManager(store: store)
            let outputs2 = RecordedOutputs()
            let sources2 = FakeSources()
            let clock2 = ManualClock()
            again.start(sources: sources2, outputs: outputs2.outputs, clock: clock2.triggerClock, awaitsProfileReport: true)
            sources2.change { $0.battery = .present(level: 50, source: .battery, isCharging: false) }
            again.observedProfile(.test(20))
            clock2.advance(by: 2)
            #expect(outputs2.events == ["profile 0A00"], "The profile from before comes back at the next start")
            #expect(TriggerStore(store: store).loadSession() == nil)
            again.stop()
        }
    }

    @Test("Stopping, even to restore the profile, keeps the record until the next start finds it spent")
    func stopKeepsTheRecord() throws {
        try withManager { manager, store, sources, outputs, clock in
            manager.save(Trigger(
                id: .test(1), condition: .batteryLevel(.init()),
                actions: [.switchProfile(profileID: .test(20), name: "Work", restorePrevious: true)]
            ))
            manager.start(sources: sources, outputs: outputs.outputs, clock: clock.triggerClock, awaitsProfileReport: true)
            manager.observedProfile(.test(10))
            sources.change { $0.battery = .present(level: 10, source: .battery, isCharging: false) }
            manager.observedProfile(.test(20))
            manager.stop()
            #expect(outputs.events == ["profile 1400", "profile 0A00"])
            #expect(TriggerStore(store: store).loadSession() != nil)

            // Next start: the profile is back to 10, so the record no longer applies and is dropped.
            let again = TriggersManager(store: store)
            let sources2 = FakeSources()
            again.start(sources: sources2, outputs: RecordedOutputs().outputs, clock: ManualClock().triggerClock, awaitsProfileReport: true)
            again.observedProfile(.test(10))
            #expect(TriggerStore(store: store).loadSession() == nil)
            again.stop()
        }
    }

    @Test("A switch whose restore was asked for is retried soon after, and left alone long after")
    func restoreRetryWindow() throws {
        for (secondsLater, retried) in [(30.0, true), (600.0, false)] {
            let suite = ScratchSuites.name("TriggersManagerTests")
            let store = try #require(UserDefaults(suiteName: suite))
            defer { ScratchSuites.remove(suite) }
            var clockTime = Date(timeIntervalSince1970: 1_800_000_000)
            let first = TriggersManager(store: store, now: { clockTime })
            first.save(Trigger(
                id: .test(1), condition: .batteryLevel(.init()),
                actions: [.switchProfile(profileID: .test(20), name: "Work", restorePrevious: true)]
            ))
            let sources = FakeSources()
            first.start(sources: sources, outputs: RecordedOutputs().outputs, clock: ManualClock().triggerClock, awaitsProfileReport: true)
            first.observedProfile(.test(10))
            sources.change { $0.battery = .present(level: 10, source: .battery, isCharging: false) }
            first.observedProfile(.test(20))
            first.stop()

            // You pick the profile the trigger had applied while the module is stopped, then start it again.
            clockTime = clockTime.addingTimeInterval(secondsLater)
            let again = TriggersManager(store: store, now: { clockTime })
            let outputs = RecordedOutputs()
            let sources2 = FakeSources()
            let clock = ManualClock()
            again.start(sources: sources2, outputs: outputs.outputs, clock: clock.triggerClock, awaitsProfileReport: true)
            sources2.change { $0.battery = .present(level: 50, source: .battery, isCharging: false) }
            again.observedProfile(.test(20))
            clock.advance(by: 2)
            #expect(outputs.events == (retried ? ["profile 0A00"] : []), "\(secondsLater) s later: \(outputs.events)")
            again.stop()
        }
    }

    @Test("The record is stamped only when a restore was actually asked for")
    func stampOnlyWithRestore() throws {
        try withManager { manager, store, sources, outputs, clock in
            manager.save(Trigger(
                id: .test(1), condition: .batteryLevel(.init()),
                actions: [.switchProfile(profileID: .test(20), name: "Work", restorePrevious: true)]
            ))
            manager.start(sources: sources, outputs: outputs.outputs, clock: clock.triggerClock, awaitsProfileReport: true)
            manager.observedProfile(.test(10))
            sources.change { $0.battery = .present(level: 10, source: .battery, isCharging: false) }
            manager.observedProfile(.test(20))
            #expect(manager.isHoldingProfileSwitch)
            // Rebrab said it is quitting: nothing is asked of it, and the record is left as it was.
            manager.stop(restoringProfile: false)
            #expect(outputs.events == ["profile 1400"])
            #expect(TriggerStore(store: store).loadSession()?.restoreRequestedAt == nil)
        }
    }

    // MARK: Places

    @Test("The editor can ask where the Mac is to fill in a place")
    func currentPlace() async throws {
        let suite = ScratchSuites.name("TriggersManagerTests")
        let store = try #require(UserDefaults(suiteName: suite))
        defer { ScratchSuites.remove(suite) }
        let manager = TriggersManager(store: store)
        let sources = FakeSources()
        sources.place = (51.5, -0.12)
        manager.start(sources: sources, outputs: RecordedOutputs().outputs, clock: ManualClock().triggerClock)
        defer { manager.stop() }
        let place = await manager.currentPlace()
        #expect(place?.latitude == 51.5)
    }
}
