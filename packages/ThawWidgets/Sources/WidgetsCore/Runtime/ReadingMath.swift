//
//  ReadingMath.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The arithmetic behind the readings that come from counters, apart from reading the counters.
enum ReadingMath {
    /// Busy and total scheduler ticks summed over every core.
    struct CPUTicks: Equatable, Sendable {
        var busy: UInt64
        var total: UInt64
    }

    /// The share of the time between two reads that the cores were busy, or nil when no time passed.
    static func cpuUsage(from previous: CPUTicks, to current: CPUTicks) -> Double? {
        guard current.total > previous.total else { return nil }
        let busy = current.busy &- previous.busy
        let total = current.total &- previous.total
        return min(max(Double(busy) / Double(total), 0), 1)
    }

    /// Activity Monitor's "Memory Used": app memory, wired and compressed, over physical memory.
    static func memoryUsed(
        internalPages: UInt64,
        purgeablePages: UInt64,
        wiredPages: UInt64,
        compressedPages: UInt64,
        pageSize: UInt64,
        physicalMemory: UInt64
    ) -> Double? {
        guard physicalMemory > 0 else { return nil }
        let appPages = internalPages > purgeablePages ? internalPages - purgeablePages : 0
        let bytes = (appPages + wiredPages + compressedPages) * pageSize
        return min(Double(bytes) / Double(physicalMemory), 1)
    }

    /// One interface's byte counters. The kernel keeps them in 32 bits, so they wrap.
    struct InterfaceCounters: Equatable, Sendable {
        var received: UInt32
        var sent: UInt32
    }

    /// Bytes per second received and sent between two reads. An interface that wasn't there before
    /// has no earlier count and adds nothing; a counter that wrapped counts the bytes across the wrap.
    static func networkRate(
        from previous: [String: InterfaceCounters], to current: [String: InterfaceCounters], seconds: Double
    ) -> (download: Double, upload: Double)? {
        guard seconds > 0 else { return nil }
        var download: UInt64 = 0
        var upload: UInt64 = 0
        for (name, now) in current {
            guard let before = previous[name] else { continue }
            download += UInt64(now.received &- before.received)
            upload += UInt64(now.sent &- before.sent)
        }
        return (Double(download) / seconds, Double(upload) / seconds)
    }

    /// A random number for a draw between 0 and 1, within the range. A reversed range is read the right way round.
    static func randomValue(_ settings: RandomSettings, draw: Double) -> Double {
        let low = min(settings.minimum, settings.maximum)
        let high = max(settings.minimum, settings.maximum)
        let unit = min(max(draw, 0), 1)
        if settings.wholeNumbers {
            let first = low.rounded(.up)
            let last = high.rounded(.down)
            guard last >= first else { return first }
            return first + min((unit * (last - first + 1)).rounded(.down), last - first)
        }
        return low + unit * (high - low)
    }
}
