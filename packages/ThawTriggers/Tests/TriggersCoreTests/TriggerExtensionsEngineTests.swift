//
//  TriggerExtensionsEngineTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import TriggersCore

@MainActor
@Suite("Reveal time, cooldown, switching all off, test runs and the log")
struct TriggerExtensionsEngineTests {
    private let vpn = Condition.vpn(.init())
    private let work = UUID.test(1)

    private func make(_ triggers: [Trigger]) -> (TriggerEngine, RecordedOutputs, ManualClock) {
        let outputs = RecordedOutputs()
        let clock = ManualClock()
        let engine = TriggerEngine(outputs: outputs.outputs, clock: clock.triggerClock)
        engine.setTriggers(triggers)
        return (engine, outputs, clock)
    }

    private func setVPN(_ connected: Bool, in engine: TriggerEngine) {
        var env = engine.environment
        env.isVPNConnected = connected
        engine.update(env)
    }

    private func show(_ duration: RevealDuration = .untilClears, cooldown: Double = 0, id: UUID? = nil) -> Trigger {
        Trigger(id: id ?? UUID(), condition: vpn, actions: [.showHiddenSection], revealDuration: duration, cooldownSeconds: cooldown)
    }

    // MARK: Reveal duration

    @Test("Until the condition clears is how triggers always worked")
    func untilClears() {
        let (engine, out, clock) = make([show()])
        setVPN(true, in: engine)
        setVPN(false, in: engine)
        clock.advance(by: 2)
        #expect(out.events == ["+section", "-section"])
    }

    @Test("For a time: shown that long even while the condition still holds, and not held again until it starts anew")
    func forTime() {
        let trigger = show(.forTime(seconds: 30))
        let (engine, out, clock) = make([trigger])
        setVPN(true, in: engine)
        clock.advance(by: 29)
        #expect(out.events == ["+section"])
        clock.advance(by: 2)
        #expect(out.events == ["+section", "-section"])
        #expect(engine.status(of: trigger) == .active, "Still acting, since the condition holds")
        engine.setTriggers([trigger])
        #expect(out.events == ["+section", "-section"], "Editing doesn't open it again")
        setVPN(false, in: engine)
        clock.advance(by: 2)
        setVPN(true, in: engine)
        clock.advance(by: 2)
        #expect(out.events == ["+section", "-section", "+section"], "A new start shows it again")
    }

    @Test("For a time: shown for the whole time even if the condition ends sooner")
    func forTimeOutlastsCondition() {
        let trigger = show(.forTime(seconds: 30))
        let (engine, out, clock) = make([trigger])
        setVPN(true, in: engine)
        setVPN(false, in: engine)
        clock.advance(by: 20)
        #expect(out.events == ["+section"])
        #expect(engine.status(of: trigger) == .holding)
        clock.advance(by: 11)
        #expect(out.events == ["+section", "-section"])
        #expect(engine.status(of: trigger) == .notMet)
    }

    @Test("Forever: stays shown after the condition clears, until the trigger is switched off, changed or removed")
    func forever() {
        var trigger = show(.forever)
        let (engine, out, clock) = make([trigger])
        setVPN(true, in: engine)
        setVPN(false, in: engine)
        clock.advance(by: 3600)
        #expect(out.events == ["+section"])
        #expect(engine.status(of: trigger) == .holding)
        setVPN(true, in: engine)
        clock.advance(by: 2)
        setVPN(false, in: engine)
        clock.advance(by: 2)
        #expect(out.events == ["+section"], "Starting again doesn't hold twice")
        trigger.isEnabled = false
        engine.setTriggers([trigger])
        #expect(out.events == ["+section", "-section"])
    }

    @Test("Until switched off holds chosen items, not only the section, and lets them go when it is switched off (TRG-027)")
    func foreverHoldsItems() {
        let item = ItemTarget(id: "test.helper:Item", name: "Item")
        var trigger = Trigger(condition: vpn, actions: [.showItems([item])], revealDuration: .forever)
        let (engine, out, clock) = make([trigger])
        setVPN(true, in: engine)
        setVPN(false, in: engine)
        clock.advance(by: 3600)
        #expect(out.events == ["+test.helper:Item"])
        #expect(engine.status(of: trigger) == .holding)
        trigger.isEnabled = false
        engine.setTriggers([trigger])
        #expect(out.events == ["+test.helper:Item", "-test.helper:Item"])
    }

    @Test("Until switched off, switched off while the condition still holds: it lets go, and shows again when switched on (TRG-027)")
    func foreverSwitchedOffWhileConditionHolds() {
        var trigger = show(.forever)
        let (engine, out, clock) = make([trigger])
        setVPN(true, in: engine)
        clock.advance(by: 3600)
        #expect(out.events == ["+section"])
        trigger.isEnabled = false
        engine.setTriggers([trigger])
        #expect(out.events == ["+section", "-section"])
        clock.advance(by: 3600)
        trigger.isEnabled = true
        engine.setTriggers([trigger])
        clock.advance(by: 2)
        #expect(out.events == ["+section", "-section", "+section"])
        #expect(engine.status(of: trigger) == .active)
    }

    @Test("Forever, then changed to until-the-condition-clears: it lets go once the condition has gone")
    func foreverChanged() {
        var trigger = show(.forever)
        let (engine, out, clock) = make([trigger])
        setVPN(true, in: engine)
        setVPN(false, in: engine)
        clock.advance(by: 2)
        trigger.revealDuration = .untilClears
        engine.setTriggers([trigger])
        #expect(out.events == ["+section", "-section"])
    }

    @Test("Forever is let go when the trigger is removed or the engine stops")
    func foreverRemovedOrStopped() {
        let (engine, out, clock) = make([show(.forever, id: work)])
        setVPN(true, in: engine)
        setVPN(false, in: engine)
        clock.advance(by: 2)
        engine.setTriggers([])
        #expect(out.events == ["+section", "-section"])
        let (second, secondOut, secondClock) = make([show(.forever)])
        setVPN(true, in: second)
        secondClock.advance(by: 2)
        second.stop()
        #expect(secondOut.events == ["+section", "-section"])
        #expect(secondClock.pendingCount == 0)
    }

    @Test("Reveal time governs items and the section, not a profile switch")
    func profilesUnaffected() {
        let profile = Trigger(
            condition: vpn, actions: [.switchProfile(profileID: .test(20), name: "P", restorePrevious: true)], revealDuration: .forever
        )
        #expect(!profile.holdsItems)
        let (engine, out, clock) = make([profile])
        engine.observedProfile(.test(10))
        setVPN(true, in: engine)
        engine.observedProfile(.test(20))
        setVPN(false, in: engine)
        clock.advance(by: 2)
        #expect(out.events == ["profile 1400", "profile 0A00"], "It still switches back when the condition ends")
    }

    @Test("Editing a held trigger's reveal duration retimes its hold")
    func retimeHold() {
        var trigger = show(.forever)
        let (engine, out, clock) = make([trigger])
        setVPN(true, in: engine)
        trigger.revealDuration = .forTime(seconds: 30)
        engine.setTriggers([trigger])
        clock.advance(by: 29)
        #expect(out.events == ["+section"])
        clock.advance(by: 2)
        #expect(out.events == ["+section", "-section"], "Forever became a fixed time and now runs out")

        var second = show(.forTime(seconds: 30))
        let (other, otherOut, otherClock) = make([second])
        setVPN(true, in: other)
        second.revealDuration = .forever
        other.setTriggers([second])
        otherClock.advance(by: 3600)
        #expect(otherOut.events == ["+section"], "The old timer doesn't end a hold that is now forever")
    }

    @Test("An unrelated edit doesn't extend a timed hold")
    func unrelatedEdit() {
        let timed = show(.forTime(seconds: 30))
        let (engine, out, clock) = make([timed])
        setVPN(true, in: engine)
        clock.advance(by: 20)
        engine.setTriggers([timed, Trigger(condition: .vpn(.init(isConnected: false)), actions: [.showHiddenSection])])
        clock.advance(by: 11)
        #expect(out.events == ["+section", "-section"], "It still ends 30 seconds after it began")
        #expect(!engine.holds.contains(timed.id))
    }

    // MARK: Cooldown

    @Test("A cooldown keeps a condition that comes and goes from showing the section again at once")
    func cooldown() {
        let trigger = show(cooldown: 45)
        let (engine, out, clock) = make([trigger])
        setVPN(true, in: engine)
        #expect(out.events == ["+section"])
        setVPN(false, in: engine)
        clock.advance(by: 2)
        setVPN(true, in: engine)
        clock.advance(by: 30)
        #expect(out.events == ["+section", "-section"], "Cooling down: no second start yet")
        #expect(engine.status(of: trigger) == .coolingDown)
        clock.advance(by: 14)
        #expect(out.events == ["+section", "-section", "+section"], "The start waits for the cooldown, and happens once it is over")
    }

    @Test("A start that was held back doesn't happen if the condition went away meanwhile")
    func cooldownDropsGoneConditions() {
        let (engine, out, clock) = make([show(cooldown: 45)])
        setVPN(true, in: engine)
        setVPN(false, in: engine)
        clock.advance(by: 2)
        setVPN(true, in: engine)
        clock.advance(by: 5)
        setVPN(false, in: engine)
        clock.advance(by: 200)
        #expect(out.events == ["+section", "-section"])
    }

    @Test("A chatty condition opens the section at most once per cooldown")
    func chatty() {
        let (engine, out, clock) = make([show(cooldown: 60)])
        for _ in 0 ..< 20 {
            setVPN(true, in: engine)
            clock.advance(by: 4)
            setVPN(false, in: engine)
            clock.advance(by: 4)
        }
        let starts = out.events.filter { $0 == "+section" }.count
        #expect(starts == 3, "160 seconds is two and a bit cooldowns, so three starts")
    }

    @Test("Without a cooldown a trigger starts again as soon as its debounce allows")
    func noCooldown() {
        let (engine, out, clock) = make([show()])
        setVPN(true, in: engine)
        setVPN(false, in: engine)
        clock.advance(by: 2)
        setVPN(true, in: engine)
        clock.advance(by: 2)
        #expect(out.events == ["+section", "-section", "+section"])
    }

    // MARK: Switching everything off

    @Test("Switching all off lets go of everything and switches the profile back")
    func suspend() {
        let profile = Trigger(id: work, condition: vpn, actions: [.switchProfile(profileID: .test(20), name: "P", restorePrevious: true)])
        let (engine, out, _) = make([show(), profile])
        engine.observedProfile(.test(10))
        setVPN(true, in: engine)
        engine.observedProfile(.test(20))
        engine.suspend(applying: nil)
        #expect(out.events == ["+section", "profile 1400", "-section", "profile 0A00"])
        engine.setTriggers([show(), profile])
        #expect(engine.log.events.contains { $0.kind == .allOff })
    }

    @Test("The profile chosen for off replaces the switch back")
    func suspendWithProfile() {
        let profile = Trigger(id: work, condition: vpn, actions: [.switchProfile(profileID: .test(20), name: "P", restorePrevious: true)])
        let (engine, out, _) = make([profile])
        engine.observedProfile(.test(10))
        setVPN(true, in: engine)
        engine.observedProfile(.test(20))
        engine.suspend(applying: .test(30))
        #expect(out.events == ["profile 1400", "profile 1E00"], "No switch back to the first profile in between")
    }

    // MARK: Test runs and the log

    @Test("A test run says what each condition reads and what would happen, and does nothing")
    func testRun() {
        let trigger = Trigger(
            condition: .all([vpn, .wifi(.init(kind: .connectedTo, networks: ["Home"]))]),
            actions: [.showHiddenSection], delaySeconds: 10
        )
        let (engine, out, _) = make([trigger])
        var env = engine.environment
        env.isVPNConnected = true
        engine.update(env)
        let run = engine.testRun(of: trigger)
        #expect(run.parts.map(\.truth) == [.yes, .unknown])
        #expect(run.overall == .unknown)
        #expect(run.missingPermissions == [.location])
        #expect(out.events.isEmpty)
        env.permissions[.location] = .granted
        env.wifi = .connected(ssid: "Home")
        engine.update(env)
        let ready = engine.testRun(of: trigger)
        #expect(ready.overall == .yes)
        #expect(ready.outcome == "The condition holds. After 10 seconds it would: Show the hidden section.")
        #expect(engine.testRun(of: show()).outcome.hasPrefix("The condition holds"))
        #expect(out.events.isEmpty, "Testing never shows anything")
    }

    @Test("A test run of a draft that isn't saved yet names no trigger in the log")
    func testRunOfUnsaved() {
        let (engine, _, _) = make([])
        _ = engine.testRun(of: show())
        #expect(engine.log.events.first?.triggerID == nil)
        #expect(engine.log.events.first?.kind == .testRun(.unknown))
    }

    @Test("The log keeps the last 50 events, newest first, and each is a bare fact")
    func logBounds() {
        let trigger = show()
        let (engine, _, clock) = make([trigger])
        for _ in 0 ..< 40 {
            setVPN(true, in: engine)
            clock.advance(by: 2)
            setVPN(false, in: engine)
            clock.advance(by: 2)
        }
        #expect(engine.log.events.count == TriggerLog.limit)
        #expect(engine.log.events.first?.kind == .stopped)
        #expect(engine.log.events.allSatisfy { $0.triggerID == trigger.id })
        #expect(engine.log.events.map(\.date) == engine.log.events.map(\.date).sorted(by: >))
        engine.clearLog()
        #expect(engine.log.events.isEmpty)
    }

    @Test("A fixed reveal time that runs out is logged as letting go")
    func holdEndedLogged() {
        let (engine, _, clock) = make([show(.forTime(seconds: 5))])
        setVPN(true, in: engine)
        clock.advance(by: 6)
        #expect(engine.log.events.map(\.kind) == [.holdEnded, .started])
    }
}
