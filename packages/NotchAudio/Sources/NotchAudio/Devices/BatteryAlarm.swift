//
//  BatteryAlarm.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// One battery whose level is watched: an AirPods component, or the Mac's own.
enum BatteryComponent: Hashable, Sendable {
    case left(DeviceIdentity)
    case right(DeviceIdentity)
    case batteryCase(DeviceIdentity)
    /// A device with one battery.
    case single(DeviceIdentity)
    case mac
}

/// The low-battery alarm for one component (S10 plan §9). It fires when a valid level drops below
/// the threshold, or on the first valid reading below it. It re-arms only on a measured recovery
/// above the threshold plus 5 points (strictly above that boundary), or an observed completed charge
/// cycle; a missing reading never re-arms it.
struct BatteryAlarm: Sendable, Equatable {
    static let hysteresis = 5

    /// False once it has fired, until it re-arms.
    private(set) var isArmed = true
    /// The threshold it last judged against, to notice an edit.
    private var threshold: Int?

    /// A reading, in percent, or nil when none could be read. Returns whether to alert.
    mutating func reading(_ level: Int?, threshold: Int) -> Bool {
        // An edit while low re-arms at the new value: a level still below it alerts once more.
        if let previous = self.threshold, previous != threshold {
            isArmed = true
        }
        self.threshold = threshold
        guard let level, (0 ... 100).contains(level) else { return false }
        if isArmed {
            guard level < threshold else { return false }
            isArmed = false
            return true
        }
        if level > threshold + Self.hysteresis {
            isArmed = true
        }
        return false
    }

    /// Charging was observed to full, or to the system's limit.
    mutating func chargeCycleCompleted() {
        isArmed = true
    }
}

/// Every component's alarm. A reconnect keeps a component's armed state from before.
struct BatteryAlarms: Sendable {
    private var alarms: [BatteryComponent: BatteryAlarm] = [:]

    mutating func reading(_ level: Int?, of component: BatteryComponent, threshold: Int) -> Bool {
        alarms[component, default: BatteryAlarm()].reading(level, threshold: threshold)
    }

    mutating func chargeCycleCompleted(_ component: BatteryComponent) {
        alarms[component, default: BatteryAlarm()].chargeCycleCompleted()
    }

    func isArmed(_ component: BatteryComponent) -> Bool {
        alarms[component]?.isArmed ?? true
    }
}
