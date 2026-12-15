//
//  TriggerEngineTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import TriggersCore

@MainActor
@Suite("Trigger engine")
struct TriggerEngineTests {
    private let low = Condition.batteryLevel(.init(threshold: .below, percent: 20))
    private let work = UUID.test(1)
    private let home = UUID.test(2)

    private func make(
        debounce: TimeInterval = 1,
        _ triggers: [Trigger]
    ) -> (TriggerEngine, RecordedOutputs, ManualClock) {
        let outputs = RecordedOutputs()
        let clock = ManualClock()
        let engine = TriggerEngine(outputs: outputs.outputs, clock: clock.triggerClock, debounce: debounce)
        engine.setTriggers(triggers)
        return (engine, outputs, clock)
    }

    private func battery(_ level: Int, in engine: TriggerEngine) {
        var env = engine.environment
        env.battery = .present(level: level, source: .battery, isCharging: false)
        engine.update(env)
    }

    private func showSection(_ condition: Condition, delay: Double = 0) -> Trigger {
        Trigger(condition: condition, actions: [.showHiddenSection], delaySeconds: delay)
    }

    @Test("The first reading acts at once; the condition ending waits out the debounce")
    func startAndStop() {
        let (engine, out, clock) = make([showSection(low)])
        battery(10, in: engine)
        #expect(out.events == ["+section"])
        battery(50, in: engine)
        #expect(out.events == ["+section"])
        clock.advance(by: 0.9)
        #expect(out.events == ["+section"])
        clock.advance(by: 0.2)
        #expect(out.events == ["+section", "-section"])
    }

    @Test("A flapping condition does nothing")
    func flapping() {
        let (engine, out, clock) = make([showSection(low)])
        battery(50, in: engine)
        for _ in 0 ..< 5 {
            battery(10, in: engine)
            clock.advance(by: 0.3)
            battery(50, in: engine)
            clock.advance(by: 0.3)
        }
        clock.advance(by: 5)
        #expect(out.events.isEmpty)
        #expect(clock.pendingCount == 0)
    }

    @Test("A condition that holds only briefly after the first reading does not act either")
    func briefAfterFirstReading() {
        let (engine, out, clock) = make([showSection(low)])
        battery(50, in: engine)
        battery(10, in: engine)
        clock.advance(by: 0.5)
        battery(50, in: engine)
        clock.advance(by: 3)
        #expect(out.events.isEmpty)
        battery(10, in: engine)
        clock.advance(by: 1.1)
        #expect(out.events == ["+section"])
    }

    @Test("A delay holds the action back until the condition has held that long")
    func delay() {
        let (engine, out, clock) = make([showSection(low, delay: 30)])
        battery(10, in: engine)
        clock.advance(by: 29)
        #expect(out.events.isEmpty)
        clock.advance(by: 2)
        #expect(out.events == ["+section"])
    }

    @Test("A reading that can't be taken changes nothing")
    func unknownKeepsState() {
        let wifi = Condition.wifi(.init(kind: .connectedTo, networks: ["Home"]))
        let (engine, out, clock) = make([showSection(wifi)])
        var env = engine.environment
        env.wifi = .connected(ssid: "Home")
        engine.update(env)
        #expect(out.events == ["+section"])
        env.wifi = .connected(ssid: nil)
        engine.update(env)
        clock.advance(by: 10)
        #expect(out.events == ["+section"], "A reading that can't be taken for a moment changes nothing")
        env.wifi = .connected(ssid: "Home")
        engine.update(env)
        clock.advance(by: 30)
        #expect(out.events == ["+section"], "and the name coming back cancels the wait")
        env.wifi = .connected(ssid: nil)
        engine.update(env)
        clock.advance(by: 1)
        env.wifi = .connected(ssid: "Cafe")
        engine.update(env)
        clock.advance(by: 9)
        #expect(out.events == ["+section"], "A Wi-Fi condition waits longer before it stops")
        clock.advance(by: 2)
        #expect(out.events == ["+section", "-section"])
    }

    @Test("A Mac rejoining Wi-Fi after wake doesn't end a Wi-Fi trigger or lay the bar out twice")
    func wifiBlip() {
        let wifi = Trigger(condition: .wifi(.init(kind: .connectedTo, networks: ["Home"])), actions: [.showHiddenSection])
        let (engine, out, clock) = make([wifi])
        var env = engine.environment
        env.wifi = .connected(ssid: "Home")
        engine.update(env)
        env.wifi = .notConnected
        engine.update(env)
        clock.advance(by: 6)
        env.wifi = .connected(ssid: "Home")
        engine.update(env)
        clock.advance(by: 30)
        #expect(out.events == ["+section"])
        env.wifi = .notConnected
        engine.update(env)
        clock.advance(by: 11)
        #expect(out.events == ["+section", "-section"], "A real departure still ends it")
    }

    @Test("Two triggers share one hold until the last one ends")
    func sharedHolds() {
        let item = ItemTarget(id: "test.helper:Item", name: "Item")
        let first = Trigger(condition: low, actions: [.showItems([item])])
        let second = Trigger(condition: .power(.init(kind: .onBattery)), actions: [.showItems([item])])
        let (engine, out, clock) = make([first, second])
        battery(10, in: engine)
        #expect(out.events == ["+test.helper:Item"])
        battery(50, in: engine)
        clock.advance(by: 2)
        #expect(out.events == ["+test.helper:Item"], "The second trigger still holds it")
        engine.setTriggers([first])
        clock.advance(by: 2)
        #expect(out.events == ["+test.helper:Item", "-test.helper:Item"])
    }

    @Test("Showing an app shows the items it has now, and follows them as they change")
    func showApp() {
        let (engine, out, clock) = make([Trigger(condition: low, actions: [.showApp(bundleID: "test.app", name: "App")])])
        out.items["test.app"] = ["test.app:A"]
        battery(10, in: engine)
        #expect(out.events == ["+test.app:A"])
        out.items["test.app"] = ["test.app:A", "test.app:B"]
        engine.itemsDidChange()
        out.items["test.app"] = ["test.app:B"]
        engine.itemsDidChange()
        #expect(out.events == ["+test.app:A", "+test.app:B", "-test.app:A"])
        battery(50, in: engine)
        clock.advance(by: 2)
        #expect(out.events.last == "-test.app:B")
    }

    @Test("A disabled trigger lets go at once")
    func disabling() {
        var trigger = showSection(low)
        let (engine, out, _) = make([trigger])
        battery(10, in: engine)
        trigger.isEnabled = false
        engine.setTriggers([trigger])
        #expect(out.events == ["+section", "-section"])
        #expect(engine.status(of: trigger) == .disabled)
    }

    @Test("Stopping lets go of everything")
    func stopping() {
        let (engine, out, _) = make([showSection(low)])
        battery(10, in: engine)
        engine.stop()
        engine.stop()
        #expect(out.events == ["+section", "-section"])
    }

    // MARK: Profiles

    private func profileTrigger(_ id: UUID, _ condition: Condition, to profile: UInt8, restore: Bool = true) -> Trigger {
        Trigger(id: id, condition: condition, actions: [.switchProfile(profileID: .test(profile), name: "P\(profile)", restorePrevious: restore)])
    }

    @Test("A profile is switched to while the condition holds and restored when it ends")
    func profileRestore() {
        let (engine, out, clock) = make([profileTrigger(work, low, to: 20)])
        engine.observedProfile(.test(10))
        battery(10, in: engine)
        #expect(out.events == ["profile 1400"])
        engine.observedProfile(.test(20))
        battery(50, in: engine)
        clock.advance(by: 2)
        #expect(out.events == ["profile 1400", "profile 0A00"])
    }

    @Test("A refused trigger reply acquires no override and cannot replay in the same condition")
    func refusedProfileEpisodeDoesNotRestoreOrRetry() throws {
        let (engine, out, clock) = make([profileTrigger(work, low, to: 20)])
        engine.profileDidChange(to: .test(10))
        battery(10, in: engine)
        let request = try #require(engine.expected?.request)
        #expect(engine.profile == nil && engine.profileOverrideOwner == nil)
        let wrong = ThawProfileReplies.Applied(
            requestID: UUID().uuidString, profileID: .test(20), episodeGeneration: request.episodeGeneration,
            outcome: .applied, settingsApplied: true, problem: nil
        )
        #expect(!engine.profileApplyFinished(wrong))
        let refused = ThawProfileReplies.Applied(
            requestID: request.requestID.uuidString, profileID: .test(20), episodeGeneration: request.episodeGeneration,
            outcome: .refused, settingsApplied: false, problem: "Backup unavailable"
        )
        #expect(engine.profileApplyFinished(refused))
        #expect(!engine.profileApplyFinished(refused))
        #expect(engine.currentProfileID == .test(10))
        #expect(!engine.endProfileOverride(of: work))
        battery(9, in: engine)
        battery(50, in: engine)
        clock.advance(by: 2)
        #expect(out.events == ["profile 1400"])
    }

    @Test("Superseded settings are historical and do not give a trigger the right to restore")
    func supersededReplyDoesNotOwnSettings() throws {
        let (engine, out, clock) = make([profileTrigger(work, low, to: 20)])
        engine.profileDidChange(to: .test(10))
        battery(10, in: engine)
        let request = try #require(engine.expected?.request)
        let old = ThawProfileReplies.Applied(
            requestID: request.requestID.uuidString, profileID: .test(20), episodeGeneration: request.episodeGeneration,
            outcome: .superseded, settingsApplied: true, problem: "A newer profile took over"
        )
        #expect(engine.profileApplyFinished(old))
        #expect(engine.currentProfileID == .test(10) && engine.profile == nil)
        battery(50, in: engine)
        clock.advance(by: 2)
        #expect(out.events == ["profile 1400"])
    }

    @Test("A mixed trigger apply has no active profile but restores its own settings when the condition ends")
    func mixedProfileEpisodeRestoresSettingsOwner() throws {
        let (engine, out, clock) = make([profileTrigger(work, low, to: 20)])
        engine.profileDidChange(to: .test(10))
        battery(10, in: engine)
        let request = try #require(engine.expected?.request)
        let mixed = ThawProfileReplies.Applied(
            requestID: request.requestID.uuidString, profileID: .test(20), episodeGeneration: request.episodeGeneration,
            outcome: .unverified, settingsApplied: true, problem: "Unverified arrangement"
        )
        #expect(engine.profileApplyFinished(mixed))
        #expect(engine.currentProfileID == nil && engine.profileOverrideOwner == nil)
        battery(50, in: engine)
        clock.advance(by: 2)
        #expect(out.events == ["profile 1400", "profile 0A00"])
    }

    @Test("Without the restore option the new profile is kept")
    func profileKeep() {
        let (engine, out, clock) = make([profileTrigger(work, low, to: 20, restore: false)])
        engine.observedProfile(.test(10))
        battery(10, in: engine)
        engine.observedProfile(.test(20))
        battery(50, in: engine)
        clock.advance(by: 2)
        #expect(out.events == ["profile 1400"])
    }

    @Test("A profile you pick yourself wins: no restore over it, and no fighting back")
    func userWins() {
        let (engine, out, clock) = make([profileTrigger(work, low, to: 20)])
        engine.observedProfile(.test(10))
        battery(10, in: engine)
        engine.observedProfile(.test(20))
        engine.observedProfile(.test(30))
        #expect(engine.status(of: engine.triggers[0]) == .yieldedToYou)
        battery(9, in: engine)
        battery(10, in: engine)
        #expect(out.events == ["profile 1400"], "The trigger didn't switch again")
        battery(50, in: engine)
        clock.advance(by: 2)
        #expect(out.events == ["profile 1400"], "and didn't restore the older profile over yours")
        // The condition changed, so it applies again next time.
        battery(10, in: engine)
        clock.advance(by: 2)
        #expect(out.events == ["profile 1400", "profile 1400"])
    }

    @Test("Ending a trigger's override switches back now, and the trigger leaves your profile alone until its condition ends")
    func endOverride() {
        let (engine, out, clock) = make([profileTrigger(work, low, to: 20)])
        engine.observedProfile(.test(10))
        battery(10, in: engine)
        engine.observedProfile(.test(20))
        #expect(engine.profileOverrideOwner == work)
        #expect(engine.endProfileOverride(of: work))
        #expect(out.events == ["profile 1400", "profile 0A00"], "the profile from before, at once")
        engine.observedProfile(.test(10))
        #expect(engine.status(of: engine.triggers[0]) == .yieldedToYou)
        #expect(engine.profileOverrideOwner == nil, "nothing left to end")
        battery(9, in: engine)
        clock.advance(by: 2)
        #expect(out.events.count == 2, "the condition still holds, and the trigger doesn't switch again")
        battery(50, in: engine)
        clock.advance(by: 2)
        #expect(out.events.count == 2, "nor restore when it ends")
        battery(10, in: engine)
        clock.advance(by: 2)
        #expect(out.events == ["profile 1400", "profile 0A00", "profile 1400"], "it applies again next time")
    }

    @Test("There's no override to end for another trigger, for one you overrode, or before a trigger switched")
    func noOverrideToEnd() {
        let (engine, out, _) = make([profileTrigger(work, low, to: 20)])
        engine.observedProfile(.test(10))
        #expect(!engine.endProfileOverride(of: work), "nothing switched yet")
        battery(10, in: engine)
        engine.observedProfile(.test(20))
        #expect(!engine.endProfileOverride(of: home))
        engine.observedProfile(.test(30))
        #expect(!engine.endProfileOverride(of: work), "you already chose a profile")
        #expect(out.events == ["profile 1400"])
    }

    @Test("When two triggers want a profile, the one higher in the list wins, and the other takes over when it ends")
    func priority() {
        let first = profileTrigger(work, low, to: 20)
        let second = profileTrigger(home, .power(.init(kind: .onBattery)), to: 30)
        let (engine, out, clock) = make([first, second])
        engine.observedProfile(.test(10))
        battery(10, in: engine)
        #expect(out.events == ["profile 1400"])
        engine.observedProfile(.test(20))
        battery(50, in: engine)
        clock.advance(by: 2)
        #expect(out.events == ["profile 1400", "profile 1E00"], "The second one takes over from the first")
        engine.observedProfile(.test(30))
        engine.setTriggers([first])
        clock.advance(by: 2)
        #expect(out.events == ["profile 1400", "profile 1E00", "profile 0A00"], "and the profile from before both returns")
    }

    @Test("Already on the profile means nothing to switch, and nothing to restore")
    func alreadyThere() {
        let (engine, out, clock) = make([profileTrigger(work, low, to: 20)])
        engine.observedProfile(.test(20))
        battery(10, in: engine)
        battery(50, in: engine)
        clock.advance(by: 2)
        #expect(out.events.isEmpty)
    }

    @Test("Stopping restores the profile it switched")
    func stopRestores() {
        let (engine, out, _) = make([profileTrigger(work, low, to: 20)])
        engine.observedProfile(.test(10))
        battery(10, in: engine)
        engine.observedProfile(.test(20))
        engine.stop()
        #expect(out.events == ["profile 1400", "profile 0A00"])
    }

    // MARK: Status

    @Test("Status says what each trigger is waiting for")
    func statuses() {
        let focus = Trigger(condition: .focus(.init()), actions: [.showHiddenSection])
        let wifiTrigger = Trigger(condition: .batteryLevel(.init()), actions: [.showHiddenSection])
        let (engine, _, clock) = make([focus, wifiTrigger])
        #expect(engine.status(of: focus) == .needsPermission(.focus, .notDetermined))
        #expect(engine.status(of: wifiTrigger) == .unknown)
        battery(50, in: engine)
        #expect(engine.status(of: wifiTrigger) == .notMet)
        battery(10, in: engine)
        #expect(engine.status(of: wifiTrigger) == .starting)
        clock.advance(by: 1.1)
        #expect(engine.status(of: wifiTrigger) == .active)
    }
}
