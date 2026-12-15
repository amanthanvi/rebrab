//
//  MacPowerWatcher.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import IOKit.ps

/// The Mac's internal battery: `IOPSNotificationCreateRunLoopSource` and `IOPSCopyPowerSourcesInfo`,
/// on the main run loop, notified only on change (S10 plan §9).
@MainActor
protocol MacPowerSource: AnyObject {
    func read() -> MacPowerState?
    func start(onChange: @escaping @MainActor () -> Void)
    func stop()
}

@MainActor
final class IOKitMacPowerSource: MacPowerSource {
    private var source: CFRunLoopSource?
    private var onChange: (@MainActor () -> Void)?

    isolated deinit {
        stop()
    }

    func read() -> MacPowerState? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        let descriptions = list.compactMap { IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] }
        return MacPowerParser.internalBattery(in: descriptions)
    }

    func start(onChange: @escaping @MainActor () -> Void) {
        guard source == nil else { return }
        self.onChange = onChange
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let created = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            // Delivered on the main run loop, where the source was added.
            MainActor.assumeIsolated {
                Unmanaged<IOKitMacPowerSource>.fromOpaque(context).takeUnretainedValue().onChange?()
            }
        }, context)?.takeRetainedValue() else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), created, .defaultMode)
        source = created
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode) }
        source = nil
        onChange = nil
    }
}
