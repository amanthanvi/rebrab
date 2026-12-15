//
//  TriggerEngineResilienceTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import TriggersCore

@MainActor
@Suite("Trigger engine: restarts, revoked access and quick changes")
struct TriggerEngineResilienceTests {
    private let low = Condition.batteryLevel(.init(threshold: .below, percent: 20))
    private let work = UUID.test(1)

    private func make(
        _ triggers: [Trigger],
        awaiting: Bool = false,
        saved: TriggerProfileSession? = nil
    ) -> (TriggerEngine, RecordedOutputs, ManualClock, SessionLog) {
        let outputs = RecordedOutputs()
        let clock = ManualClock()
        let log = SessionLog()
        let engine = TriggerEngine(
            outputs: outputs.outputs, clock: clock.triggerClock, awaitingProfileReport: awaiting, savedSession: saved
        )
        engine.onSessionChange = { log.sessions.append($0) }
        engine.setTriggers(triggers)
        return (engine, outputs, clock, log)
    }

    @MainActor
    final class SessionLog {
        var sessions: [TriggerProfileSession?] = []
    }

    private func battery(_ level: Int, in engine: TriggerEngine) {
        var env = engine.environment
        env.battery = .present(level: level, source: .battery, isCharging: false)
        engine.update(env)
    }

    private func profileTrigger(to profile: UInt8, restore: Bool = true) -> Trigger {
        Trigger(id: work, condition: low, actions: [.switchProfile(profileID: .test(profile), name: "P\(profile)", restorePrevious: restore)])
    }

    // MARK: Starting while a condition already holds

    @Test("A trigger already acting at start waits for the active profile, then switches and can switch back")
    func awaitsProfileReport() {
        let (engine, out, clock, _) = make([profileTrigger(to: 20)], awaiting: true)
        battery(10, in: engine)
        #expect(out.events.isEmpty, "Nothing to switch back to is known yet")
        engine.observedProfile(.test(10))
        #expect(out.events == ["profile 1400"])
        engine.observedProfile(.test(20))
        battery(50, in: engine)
        clock.advance(by: 2)
        #expect(out.events == ["profile 1400", "profile 0A00"], "A login inside the window still switches back at its end")
    }

    @Test("Holds don't wait for the profile")
    func holdsDontWait() {
        let (engine, out, _, _) = make([Trigger(condition: low, actions: [.showHiddenSection])], awaiting: true)
        battery(10, in: engine)
        #expect(out.events == ["+section"])
    }

    @Test("With no active profile to report, the switch goes ahead with nothing to restore")
    func noProfileToReport() {
        let (engine, out, clock, _) = make([profileTrigger(to: 20)], awaiting: true)
        battery(10, in: engine)
        engine.stopWaitingForProfile()
        #expect(out.events == ["profile 1400"])
        engine.observedProfile(.test(20))
        battery(50, in: engine)
        clock.advance(by: 2)
        #expect(out.events == ["profile 1400"])
    }

    @Test("Giving up waiting for a profile doesn't delete the switch left from before; a profile named later takes it up")
    func givingUpKeepsTheSavedSwitch() {
        let (engine, out, clock, log) = make([profileTrigger(to: 20)], awaiting: true, saved: adoptable())
        engine.stopWaitingForProfile()
        #expect(log.sessions.isEmpty, "The record is untouched")
        engine.observedProfile(.test(20))
        #expect(out.events.isEmpty, "Taken up: already on the profile, nothing sent")
        battery(50, in: engine)
        clock.advance(by: 2)
        #expect(out.events == ["profile 0A00"])
    }

    @Test("A switch left from before a restart is taken up if it is still in force, and undone")
    func savedSessionStillInForce() {
        let saved = TriggerProfileSession(owner: work, applied: .test(20), restoreTo: .test(10), restores: true)
        let (engine, out, clock, _) = make([profileTrigger(to: 20)], awaiting: true, saved: saved)
        battery(10, in: engine)
        engine.observedProfile(.test(20))
        #expect(out.events.isEmpty, "Already on the profile, so nothing is sent again")
        battery(50, in: engine)
        clock.advance(by: 2)
        #expect(out.events == ["profile 0A00"], "The condition ended while the module was away; the profile from before comes back")
    }

    @Test("A switch left from before a restart is dropped if you changed profile in the meantime")
    func savedSessionOverridden() {
        let saved = TriggerProfileSession(owner: work, applied: .test(20), restoreTo: .test(10), restores: true)
        let (engine, out, clock, log) = make([profileTrigger(to: 20)], awaiting: true, saved: saved)
        engine.observedProfile(.test(30))
        #expect(log.sessions.last == .some(nil))
        battery(10, in: engine)
        engine.observedProfile(.test(20))
        battery(50, in: engine)
        clock.advance(by: 2)
        #expect(out.events == ["profile 1400", "profile 1E00"], "A new session from 30, not a restore to 10")
    }

    private func adoptable() -> TriggerProfileSession {
        TriggerProfileSession(owner: work, applied: .test(20), restoreTo: .test(10), restores: true)
    }

    @Test("A switch taken up at start isn't undone and done again while its trigger waits for a reading")
    func adoptedSessionWaitsForReading() {
        let (engine, out, clock, _) = make([profileTrigger(to: 20)], awaiting: true, saved: adoptable())
        engine.observedProfile(.test(20))
        #expect(out.events.isEmpty, "No reading yet: the trigger might still hold")
        clock.advance(by: 5)
        battery(10, in: engine)
        #expect(out.events.isEmpty, "It started; nothing to undo or redo")
        engine.stop()
        #expect(out.events == ["profile 0A00"])
    }

    @Test("A delay that begins late, after the adoption hold's time, still doesn't undo and redo the switch")
    func adoptedSessionWithLateReading() {
        var trigger = profileTrigger(to: 20)
        trigger.delaySeconds = 60
        let (engine, out, clock, _) = make([trigger], awaiting: true, saved: adoptable())
        engine.observedProfile(.test(20))
        clock.advance(by: 10)
        battery(10, in: engine)
        clock.advance(by: 55)
        #expect(out.events.isEmpty, "The hold's 61 s are up, but the trigger is still about to start")
        clock.advance(by: 10)
        #expect(engine.isActive(work))
        #expect(out.events.isEmpty)
    }

    @Test("A start that doesn't happen lets the adopted switch be undone")
    func adoptedSessionWhenStartIsCancelled() {
        var trigger = profileTrigger(to: 20)
        trigger.delaySeconds = 60
        let (engine, out, clock, _) = make([trigger], awaiting: true, saved: adoptable())
        engine.observedProfile(.test(20))
        battery(10, in: engine)
        clock.advance(by: 70)
        #expect(engine.isActive(work))
        battery(50, in: engine)
        clock.advance(by: 2)
        #expect(out.events == ["profile 0A00"])
    }

    @Test("Stopping says whether it asked for a profile to be switched back")
    func stopReportsRestore() {
        let (engine, _, _, _) = make([profileTrigger(to: 20)])
        engine.observedProfile(.test(10))
        battery(10, in: engine)
        engine.observedProfile(.test(20))
        #expect(engine.stop(restoreProfile: false) == false)
        let (quiet, _, _, _) = make([Trigger(condition: low, actions: [.showHiddenSection])])
        battery(10, in: quiet)
        #expect(quiet.stop() == false, "Nothing to switch back")
        let (switched, _, _, _) = make([profileTrigger(to: 20)])
        switched.observedProfile(.test(10))
        battery(10, in: switched)
        #expect(switched.stop() == false, "A pending request never owns settings to restore")
    }

    @Test("A switch taken up at start is undone once its trigger reads as not holding")
    func adoptedSessionEnds() {
        let (engine, out, _, _) = make([profileTrigger(to: 20)], awaiting: true, saved: adoptable())
        engine.observedProfile(.test(20))
        battery(50, in: engine)
        #expect(out.events == ["profile 0A00"])
    }

    @Test("A switch taken up at start is undone if its trigger is never read within the grace period")
    func adoptedSessionTimesOut() {
        let (engine, out, clock, _) = make([profileTrigger(to: 20)], awaiting: true, saved: adoptable())
        engine.observedProfile(.test(20))
        clock.advance(by: 14)
        #expect(out.events.isEmpty)
        clock.advance(by: 2)
        #expect(out.events == ["profile 0A00"])
    }

    @Test("The switch to undo is saved after its apply confirms and cleared when the condition ends")
    func sessionIsReported() {
        let (engine, _, clock, log) = make([profileTrigger(to: 20)])
        engine.observedProfile(.test(10))
        battery(10, in: engine)
        #expect(log.sessions.isEmpty)
        engine.observedProfile(.test(20))
        #expect(log.sessions.last == TriggerProfileSession(owner: work, applied: .test(20), restoreTo: .test(10), restores: true))
        battery(50, in: engine)
        clock.advance(by: 2)
        #expect(log.sessions.last == .some(nil))
    }

    @Test("Stopping without restoring leaves the switch in place and in the record")
    func stopWithoutRestoring() {
        let (engine, out, _, log) = make([profileTrigger(to: 20)])
        engine.observedProfile(.test(10))
        battery(10, in: engine)
        engine.observedProfile(.test(20))
        let before = log.sessions.count
        engine.stop(restoreProfile: false)
        #expect(out.events == ["profile 1400"])
        #expect(log.sessions.count == before)
    }

    // MARK: Quick changes

    @Test("A trigger that ends and starts again quickly doesn't take its own confirmations for your choice")
    func offAndOnQuickly() throws {
        let trigger = profileTrigger(to: 20)
        let (engine, out, clock, _) = make([trigger])
        engine.observedProfile(.test(10))
        battery(10, in: engine)
        engine.observedProfile(.test(20))
        battery(50, in: engine)
        clock.advance(by: 1.1)
        #expect(out.events == ["profile 1400", "profile 0A00"])
        let restore = try #require(engine.expected?.request)
        battery(10, in: engine)
        clock.advance(by: 1.1)
        #expect(out.events == ["profile 1400", "profile 0A00", "profile 1400"])
        let stale = ThawProfileReplies.Applied(
            requestID: restore.requestID.uuidString, profileID: restore.profileID, episodeGeneration: restore.episodeGeneration,
            outcome: .applied, settingsApplied: true, problem: nil
        )
        #expect(!engine.profileApplyFinished(stale))
        engine.observedProfile(.test(20))
        #expect(engine.status(of: trigger) == .active, "Not yielded to you: you changed nothing")
        battery(50, in: engine)
        clock.advance(by: 1.1)
        #expect(out.events.last == "profile 0A00", "and it still switches back at the end")
    }

    @Test("A switch that is never confirmed is forgotten, so a later change of yours counts")
    func unconfirmedSwitchExpires() {
        let trigger = profileTrigger(to: 20)
        let (engine, _, clock, _) = make([trigger])
        engine.observedProfile(.test(10))
        battery(10, in: engine)
        clock.advance(by: TriggerEngine.confirmationWindow + 1)
        engine.observedProfile(.test(20))
        engine.observedProfile(.test(30))
        #expect(engine.status(of: trigger) == .yieldedToYou)
    }

    // MARK: Withdrawn access

    private func wifiTrigger() -> Trigger {
        Trigger(condition: .wifi(.init(kind: .connectedTo, networks: ["Home"])), actions: [.showHiddenSection])
    }

    @Test("A trigger whose permission is taken away stops after a grace period, and says it is active until then")
    func revokedPermission() {
        let trigger = wifiTrigger()
        let (engine, out, clock, _) = make([trigger])
        var env = engine.environment
        env.permissions[.location] = .granted
        env.wifi = .connected(ssid: "Home")
        engine.update(env)
        #expect(out.events == ["+section"])
        env.permissions[.location] = .denied
        env.wifi = .connected(ssid: nil)
        engine.update(env)
        #expect(engine.status(of: trigger) == .active)
        clock.advance(by: 14)
        #expect(out.events == ["+section"])
        #expect(engine.status(of: trigger) == .active)
        clock.advance(by: 2)
        #expect(out.events == ["+section", "-section"])
        #expect(engine.status(of: trigger) == .needsPermission(.location, .denied))
    }

    @Test("A revoked permission also restores the profile that was switched")
    func revokedPermissionRestoresProfile() {
        let trigger = Trigger(
            condition: .wifi(.init(kind: .connectedTo, networks: ["Home"])),
            actions: [.switchProfile(profileID: .test(20), name: "Home", restorePrevious: true)]
        )
        let (engine, out, clock, _) = make([trigger])
        engine.observedProfile(.test(10))
        var env = engine.environment
        env.permissions[.location] = .granted
        env.wifi = .connected(ssid: "Home")
        engine.update(env)
        engine.observedProfile(.test(20))
        env.permissions[.location] = .denied
        env.wifi = .connected(ssid: nil)
        engine.update(env)
        clock.advance(by: 16)
        #expect(out.events == ["profile 1400", "profile 0A00"])
    }

    @Test("A script that keeps failing ends the trigger, and the status says why")
    func failingScript() {
        let script = ScriptCondition(path: "/tmp/check.sh")
        let trigger = Trigger(condition: .script(script), actions: [.showHiddenSection])
        let (engine, out, clock, _) = make([trigger])
        var env = engine.environment
        env.scripts[script.readingKey] = .yes
        engine.update(env)
        #expect(out.events == ["+section"])
        env.scripts[script.readingKey] = .failed
        engine.update(env)
        clock.advance(by: 60)
        #expect(out.events == ["+section"], "Two runs have to fail, not one: the interval and the timeout first")
        clock.advance(by: 6)
        #expect(out.events == ["+section", "-section"])
        #expect(engine.status(of: trigger) == .scriptFailed)
    }

    @Test("A name that can't be read while Location is allowed ends nothing")
    func unreadableWithPermission() {
        let (engine, out, clock, _) = make([wifiTrigger()])
        var env = engine.environment
        env.permissions[.location] = .granted
        env.wifi = .connected(ssid: "Home")
        engine.update(env)
        env.wifi = .connected(ssid: nil)
        engine.update(env)
        clock.advance(by: 120)
        #expect(out.events == ["+section"], "Between networks says nothing about the condition ending")
    }

    @Test("A fix too coarse to place the Mac changes nothing for a trigger that is acting")
    func coarseFix() {
        let place = PlaceCondition(name: "Home", latitude: 51.5, longitude: -0.12, radius: 200, isInside: true)
        let (engine, out, clock, _) = make([Trigger(condition: .place(place), actions: [.showHiddenSection])])
        var env = engine.environment
        env.permissions[.location] = .granted
        env.location = .fix(latitude: 51.5, longitude: -0.12, accuracy: 10)
        engine.update(env)
        env.location = .fix(latitude: 51.5, longitude: -0.12, accuracy: 5000)
        engine.update(env)
        clock.advance(by: 120)
        #expect(out.events == ["+section"])
    }

    @Test("An any-of trigger ends when its real cause does, even if a coarse fix can't place the Mac")
    func anyOfWithCoarseFix() {
        let office = PlaceCondition(name: "Office", latitude: 51.5, longitude: -0.12, radius: 200, isInside: true)
        let zoom = AppCondition(bundleID: "us.zoom.xos", name: "Zoom")
        let trigger = Trigger(condition: .any([.appRunning(zoom), .place(office)]), actions: [.showHiddenSection])
        let (engine, out, clock, _) = make([trigger])
        var env = engine.environment
        env.permissions[.location] = .granted
        env.location = .fix(latitude: 51.77, longitude: -0.12, accuracy: 1500)
        env.runningApps = ["us.zoom.xos"]
        engine.update(env)
        #expect(out.events == ["+section"])
        env.runningApps = []
        engine.update(env)
        clock.advance(by: 2)
        #expect(out.events == ["+section", "-section"], "The fix is coarse but wholly far from the office")
    }

    @Test("A switch taken up at start waits out a long delay of its trigger too")
    func adoptedSessionWaitsOutTheDelay() {
        var trigger = profileTrigger(to: 20)
        trigger.delaySeconds = 60
        let (engine, out, clock, _) = make([trigger], awaiting: true, saved: adoptable())
        engine.observedProfile(.test(20))
        battery(10, in: engine)
        clock.advance(by: 59)
        #expect(out.events.isEmpty, "Not undone while the trigger is still waiting to start")
        clock.advance(by: 2)
        #expect(out.events.isEmpty, "It started; nothing to redo")
        #expect(engine.isActive(work))
    }

    @Test("A trigger that never started and can't be read just waits")
    func unreadableAtStart() {
        let trigger = wifiTrigger()
        let (engine, out, clock, _) = make([trigger])
        var env = engine.environment
        env.wifi = .connected(ssid: nil)
        engine.update(env)
        clock.advance(by: 60)
        #expect(out.events.isEmpty)
        #expect(clock.pendingCount == 0)
    }

    // MARK: Hysteresis

    @Test("A battery hovering at the threshold doesn't start and stop the trigger")
    func hysteresis() {
        let (engine, out, clock, _) = make([Trigger(condition: low, actions: [.showHiddenSection])])
        battery(19, in: engine)
        #expect(out.events == ["+section"])
        for level in [20, 19, 21, 20, 19] {
            battery(level, in: engine)
            clock.advance(by: 3)
        }
        #expect(out.events == ["+section"])
        battery(22, in: engine)
        clock.advance(by: 2)
        #expect(out.events == ["+section", "-section"])
    }
}
