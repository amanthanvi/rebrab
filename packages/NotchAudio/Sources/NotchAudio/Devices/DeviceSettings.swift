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
        static let macCharging = "macCharging"
        static let macCharged = "macCharged"
        static let macLow = "macLow"
        static let airPodsLow = "airPodsLow"
        static let airPodsDisconnects = "airPodsDisconnects"
        static let deviceDisconnects = "deviceDisconnects"
        static let deviceBattery = "deviceBattery"
        static let deviceThreshold = "deviceThreshold"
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
    var macCharging: Bool { didSet { defaults.set(macCharging, forKey: Key.macCharging) } }
    var macCharged: Bool { didSet { defaults.set(macCharged, forKey: Key.macCharged) } }
    var macLow: Bool { didSet { defaults.set(macLow, forKey: Key.macLow) } }
    var airPodsLow: Bool { didSet { defaults.set(airPodsLow, forKey: Key.airPodsLow) } }
    var airPodsDisconnects: Bool { didSet { defaults.set(airPodsDisconnects, forKey: Key.airPodsDisconnects) } }
    var deviceDisconnects: Bool { didSet { defaults.set(deviceDisconnects, forKey: Key.deviceDisconnects) } }
    var deviceBattery: Bool { didSet { defaults.set(deviceBattery, forKey: Key.deviceBattery) } }
    var deviceThreshold: Int { didSet { defaults.set(deviceThreshold, forKey: Key.deviceThreshold) } }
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
        macCharging = defaults.bool(forKey: Key.macCharging, default: true)
        macCharged = defaults.bool(forKey: Key.macCharged, default: true)
        macLow = defaults.bool(forKey: Key.macLow, default: true)
        airPodsLow = defaults.bool(forKey: Key.airPodsLow, default: true)
        airPodsDisconnects = defaults.bool(forKey: Key.airPodsDisconnects, default: true)
        deviceDisconnects = defaults.bool(forKey: Key.deviceDisconnects, default: true)
        deviceBattery = defaults.bool(forKey: Key.deviceBattery, default: false)
        deviceThreshold = Self.threshold(defaults.object(forKey: Key.deviceThreshold))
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

    var needsPower: Bool {
        macBattery && (macCharging || macCharged || macLow)
    }

    func showsConnection(for kind: DeviceKind) -> Bool {
        kind.isAudioAccessory ? airPods : devices
    }

    func readsBattery(for kind: DeviceKind) -> Bool {
        kind.isAudioAccessory ? airPods : devices && deviceBattery
    }

    func showsDisconnect(for kind: DeviceKind) -> Bool {
        showsConnection(for: kind) && (kind.isAudioAccessory ? airPodsDisconnects : deviceDisconnects)
    }

    func warnsWhenLow(accessory: Bool) -> Bool {
        accessory ? airPods && airPodsLow : devices && deviceBattery
    }

    func wants(_ content: DeviceBanner.Content) -> Bool {
        switch content {
        case let .connected(_, kind, _): showsConnection(for: kind)
        case let .disconnected(_, kind): showsDisconnect(for: kind)
        case let .deviceLow(_, _, isAccessory): warnsWhenLow(accessory: isAccessory)
        case .pluggedIn, .charging: macBattery && macCharging
        case .charged: macBattery && macCharged
        case .macLow: macBattery && macLow
        }
    }
}
