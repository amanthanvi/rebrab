//
//  PowerWatcher.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import IOKit.ps
import TriggersCore

/// Reads the battery and tells the engine when the charge or the power source changes. macOS calls the
/// observer, so nothing looks over and over.
@MainActor
final class PowerWatcher {
    private var source: CFRunLoopSource?
    private var onChange: (@MainActor () -> Void)?

    var isRunning: Bool {
        source != nil
    }

    func start(onChange: @escaping @MainActor () -> Void) {
        guard source == nil else { return }
        self.onChange = onChange
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let created = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let watcher = Unmanaged<PowerWatcher>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { watcher.onChange?() }
        }, context)?.takeRetainedValue() else { return }
        source = created
        CFRunLoopAddSource(CFRunLoopGetMain(), created, .commonModes)
    }

    func stop() {
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        source = nil
        onChange = nil
    }

    static func read() -> BatteryReading {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return .unknown }
        for entry in list {
            guard let description = IOPSGetPowerSourceDescription(info, entry)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0
            else { continue }
            let onAdapter = description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            return .present(
                level: min(100, max(0, Int((Double(current) / Double(maximum) * 100).rounded()))),
                source: onAdapter ? .adapter : .battery,
                isCharging: description[kIOPSIsChargingKey] as? Bool ?? false
            )
        }
        return .absent
    }
}
