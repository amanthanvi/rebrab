//
//  GPUSource.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import IOKit

/// Drivers may publish a device-wide percentage in the I/O registry. Report the
/// busiest accelerator with a reading. No driver counter means no reading.
enum GPUSource {
    static func read() -> Double? {
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("IOAccelerator"),
              IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var reports: [[String: Any]] = []
        while !Task.isCancelled {
            let device = IOIteratorNext(iterator)
            guard device != 0 else { break }
            defer { IOObjectRelease(device) }
            let result = IORegistryEntryCreateCFProperty(device, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)
            if let statistics = result?.takeRetainedValue() as? [String: Any] { reports.append(statistics) }
        }
        return fraction(from: reports)
    }

    static func fraction(from reports: [[String: Any]]) -> Double? {
        reports.compactMap { report -> Double? in
            guard let number = report["Device Utilization %"] as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID(), (0 ... 100).contains(number.doubleValue) else { return nil }
            return number.doubleValue / 100
        }.max()
    }
}
