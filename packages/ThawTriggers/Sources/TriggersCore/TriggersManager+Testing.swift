//
//  TriggersManager+Testing.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension TriggersManager {
    /// Sources a trigger being edited needs run only while its editor is open, so Right Now and Test Run read
    /// something before the trigger is saved. A script is never run for it, and nothing here asks macOS for a
    /// permission or starts a source that needs one (Location, Focus): those readings stay unknown, and the editor
    /// says what the trigger needs. Bluetooth is the exception that only reads: its source touches nothing until
    /// Bluetooth access has been allowed, so with access the editor shows the live reading and without it, none.
    public func previewSources(for condition: Condition?) {
        let wanted = (condition?.sources ?? []).subtracting([.location, .focus, .scripts])
        guard wanted != previewKinds else { return }
        previewKinds = wanted
        reconfigureSources()
    }

    /// What a trigger being edited would do now, as the engine reads the Mac. It acts on nothing, and says so in the log.
    @discardableResult
    public func testRun(_ trigger: Trigger) -> TriggerTestRun {
        guard let engine else { return trigger.testRun(in: environment) }
        let run = engine.testRun(of: trigger)
        engineChanged()
        return run
    }

    /// The readings as they are now, without a log line, for the editor to show beside each condition.
    public func liveRun(_ trigger: Trigger) -> TriggerTestRun {
        trigger.testRun(in: environment)
    }

    public func clearLog() {
        engine?.clearLog()
        events = []
    }
}
