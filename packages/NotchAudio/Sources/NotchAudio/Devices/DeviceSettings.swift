//
//  DeviceSettings.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI
import Observation

/// The AirPods, Bluetooth device and battery settings, in the HUDs module's defaults (S10 plan §5,
/// §9). Each banner has its own length, from the banner list, and each threshold is a setting.
@MainActor
@Observable
final class DeviceSettings {
    enum Key {
        static let airPods = "airPodsAlerts"
        static let devices = "deviceAlerts"
        static let macBattery = "macBatteryAlerts"
        static let airPodsThreshold = "airPodsThreshold"
        static let macThreshold = "macThreshold"
        static let airPodsSeconds = "airPodsSeconds"
        static let deviceSeconds = "deviceSeconds"
        static let macSeconds = "macBatterySeconds"
        static let lowBatterySeconds = "lowBatterySeconds"
    }

    static let thresholds = [5, 10, 15, 20, 30]

    @ObservationIgnored private let defaults: NotchDefaults

    /// AirPods and Beats connections and their battery (needs Bluetooth).
    var airPods: Bool { didSet { defaults.set(airPods, forKey: Key.airPods) } }
    /// Any other Bluetooth device connecting or disconnecting (needs Bluetooth).
    var devices: Bool { didSet { defaults.set(devices, forKey: Key.devices) } }
    /// The Mac plugged in, charged and low (no permission).
    var macBattery: Bool { didSet { defaults.set(macBattery, forKey: Key.macBattery) } }
    var airPodsThreshold: Int { didSet { defaults.set(airPodsThreshold, forKey: Key.airPodsThreshold) } }
    var macThreshold: Int { didSet { defaults.set(macThreshold, forKey: Key.macThreshold) } }
    var airPodsSeconds: TimeInterval { didSet { defaults.set(airPodsSeconds, forKey: Key.airPodsSeconds) } }
    var deviceSeconds: TimeInterval { didSet { defaults.set(deviceSeconds, forKey: Key.deviceSeconds) } }
    var macSeconds: TimeInterval { didSet { defaults.set(macSeconds, forKey: Key.macSeconds) } }
    var lowBatterySeconds: TimeInterval { didSet { defaults.set(lowBatterySeconds, forKey: Key.lowBatterySeconds) } }

    init(defaults: NotchDefaults) {
        self.defaults = defaults
        airPods = defaults.bool(forKey: Key.airPods, default: false)
        devices = defaults.bool(forKey: Key.devices, default: false)
        macBattery = defaults.bool(forKey: Key.macBattery, default: true)
        airPodsThreshold = Self.threshold(defaults.object(forKey: Key.airPodsThreshold))
        macThreshold = Self.threshold(defaults.object(forKey: Key.macThreshold))
        airPodsSeconds = NotchBannerDuration.valid(defaults.object(forKey: Key.airPodsSeconds), fallback: 5)
        deviceSeconds = NotchBannerDuration.valid(defaults.object(forKey: Key.deviceSeconds), fallback: 3)
        macSeconds = NotchBannerDuration.valid(defaults.object(forKey: Key.macSeconds), fallback: 3)
        lowBatterySeconds = NotchBannerDuration.valid(defaults.object(forKey: Key.lowBatterySeconds), fallback: 10)
    }

    /// 10% unless a listed threshold is stored.
    private static func threshold(_ stored: Any?) -> Int {
        guard let value = (stored as? NSNumber)?.intValue, thresholds.contains(value) else { return 10 }
        return value
    }

    /// Whether any part that needs Bluetooth is on.
    var needsBluetooth: Bool {
        airPods || devices
    }
}
