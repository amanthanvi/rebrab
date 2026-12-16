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
        let shown = Set(condition?.watchedImages ?? [])
        controls.preview.removeAll { !shown.contains($0) }
        refreshControls()
        let wanted = (condition?.sources ?? []).subtracting([.location, .focus, .scripts])
        guard wanted != previewKinds else { return }
        previewKinds = wanted
        reconfigureSources()
    }

    /// Opening a disabled rule or adding a condition doesn't start recording. The
    /// editor's explicit request lasts only while that icon remains in this editor.
    public func previewImage(_ item: ItemTarget) {
        guard areTriggersOn, engine?.canAct == true, ItemImageCondition(item: item).isValid else { return }
        if !controls.preview.contains(item.id) { controls.preview.append(item.id) }
        refreshControls()
    }

    /// Read the observable snapshot for editor updates, then check the time again
    /// in case a click or preview arrives before the queued expiry callback.
    private var previewReading: TriggerEnvironment {
        var reading = environment
        reading.imageDate = engine?.currentReading.imageDate
        return reading
    }

    public func imageReference(for id: String) -> Data? {
        guard engine?.canAct == true else { return nil }
        let reading = previewReading
        return reading.imageReference(for: id, at: reading.imageTime)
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
        trigger.testRun(in: previewReading)
    }

    public func clearLog() {
        engine?.clearLog()
        events = []
    }
}
