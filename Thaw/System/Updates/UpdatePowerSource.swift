//
//  UpdatePowerSource.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import IOKit.ps

@MainActor
protocol UpdatePowerSource: AnyObject {
    var onBattery: Bool { get }
    func start(onChange: @escaping @MainActor () -> Void)
    func stop()
}

/// IOKit also reports changes to charge level. Only switching power sources changes the schedule.
@MainActor
final class UpdatePowerMonitor: UpdatePowerSource {
    private var source: CFRunLoopSource?
    private var changed: (@MainActor () -> Void)?
    private var lastOnBattery = false

    var onBattery: Bool {
        IOPSGetProvidingPowerSourceType(nil)?.takeUnretainedValue() as String? == kIOPSBatteryPowerValue
    }

    isolated deinit { stop() }

    func start(onChange: @escaping @MainActor () -> Void) {
        guard source == nil else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let observer = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            MainActor.assumeIsolated {
                Unmanaged<UpdatePowerMonitor>.fromOpaque(context).takeUnretainedValue().powerChanged()
            }
        }, context)?.takeRetainedValue() else { return }
        source = observer
        changed = onChange
        CFRunLoopAddSource(CFRunLoopGetMain(), observer, .commonModes)
        lastOnBattery = onBattery
    }

    private func powerChanged() {
        let current = onBattery
        guard current != lastOnBattery else { return }
        lastOnBattery = current
        changed?()
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        source = nil
        changed = nil
    }
}
