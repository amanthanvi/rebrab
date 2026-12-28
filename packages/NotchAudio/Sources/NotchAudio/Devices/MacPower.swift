//
//  MacPower.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import IOKit.ps

/// The Mac's internal battery, read from IOKit power sources (S10 plan §9).
struct MacPowerState: Sendable, Equatable {
    enum Charged: Sendable, Equatable {
        /// Fully charged, by the power source's own flag.
        case full
    }

    /// Percent, 0 to 100.
    var level: Int
    var isPluggedIn: Bool
    var isCharging: Bool
    /// Only a confirmed state: the fully-charged flag. A pause whose reason public data doesn't give,
    /// a limit held by Optimized Charging, or a level that merely reads 100% is nil.
    var charged: Charged?
}

/// Parses one power source's description dictionary (`IOPSGetPowerSourceDescription`). Pure, so it is
/// tested from captured dictionaries.
enum MacPowerParser {
    // "Charged to N%" isn't shown: the key some code reads for Optimized Charging isn't in the
    // public IOPSKeys.h, so it isn't read here. It waits for sanitized macOS 27.2 captures showing
    // which public fields identify Optimized Charging and a set limit; until then such a charge
    // shows as plugged in.

    /// The internal battery among the sources, or nil (a Mac with none, or nothing readable).
    static func internalBattery(in sources: [[String: Any]]) -> MacPowerState? {
        sources.lazy.compactMap(parse).first
    }

    static func parse(_ source: [String: Any]) -> MacPowerState? {
        guard source[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
              (source[kIOPSIsPresentKey] as? Bool) ?? true,
              let power = source[kIOPSPowerSourceStateKey] as? String, power == kIOPSACPowerValue || power == kIOPSBatteryPowerValue,
              let current = capacity(source[kIOPSCurrentCapacityKey]),
              let maximum = capacity(source[kIOPSMaxCapacityKey]), maximum > 0, current <= maximum
        else { return nil }
        let level = Int((Double(current) / Double(maximum) * 100).rounded())
        let pluggedIn = power == kIOPSACPowerValue
        let charging = pluggedIn && source[kIOPSIsChargingKey] as? Bool == true
        // Only the affirmative flag: a capacity that rounds to 100% with the flags missing isn't enough.
        let charged: MacPowerState.Charged? = pluggedIn && !charging && (source[kIOPSIsChargedKey] as? Bool) == true ? .full : nil
        return MacPowerState(level: level, isPluggedIn: pluggedIn, isCharging: charging, charged: charged)
    }

    private static func capacity(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let capacity = Int(exactly: number.doubleValue), capacity >= 0
        else { return nil }
        return capacity
    }
}
