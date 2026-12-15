//
//  TriggerEngineOwnReapplyTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import TriggersCore

/// Rebrab applies the active profile again for a Space, a spacing relaunch or a settle, and says so with an untagged
/// active-profile event. Naming the winning trigger's own profile isn't you overriding it (PRF-019 review, N5).
@MainActor
@Suite("Trigger engine: Rebrab's own reapplies")
struct TriggerEngineOwnReapplyTests {
    @Test("Rebrab applying the winning trigger's profile again isn't yours; another profile is")
    func ownReapplyIsNotAnOverride() {
        let outputs = RecordedOutputs()
        let clock = ManualClock()
        let engine = TriggerEngine(outputs: outputs.outputs, clock: clock.triggerClock)
        let trigger = Trigger(
            id: .test(1),
            condition: .batteryLevel(.init(threshold: .below, percent: 20)),
            actions: [.switchProfile(profileID: .test(20), name: "P20", restorePrevious: true)]
        )
        engine.setTriggers([trigger])
        engine.observedProfile(.test(10))
        var env = engine.environment
        env.battery = .present(level: 10, source: .battery, isCharging: false)
        engine.update(env)
        engine.observedProfile(.test(20))
        #expect(engine.status(of: trigger) == .active)

        engine.profileDidChange(to: .test(20))
        #expect(engine.status(of: trigger) == .active, "the reapply named the trigger's own profile")

        engine.profileDidChange(to: .test(30))
        #expect(engine.status(of: trigger) == .yieldedToYou)
    }
}
