//
//  DeviceBanner.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import NotchCoreUI
import Observation

/// What one of the module's banners says.
struct DeviceBanner: Sendable, Equatable {
    /// One battery below its threshold.
    struct Low: Sendable, Equatable {
        /// "Left", "Right", "Case", or nil for a single battery.
        var component: String?
        var level: Int
    }

    enum Content: Sendable, Equatable {
        case connected(name: String?, kind: DeviceKind, levels: DeviceBatteryLevels?)
        case disconnected(name: String?, kind: DeviceKind)
        case pluggedIn(level: Int)
        case charging(level: Int)
        case charged
        /// A device's components below its threshold, all in one banner.
        case deviceLow(name: String, components: [Low], isAccessory: Bool = true)
        /// The Mac below its threshold.
        case macLow(level: Int)
    }

    var content: Content
}

/// The banners the views draw, by activity key.
@MainActor
@Observable
final class DevicesModel {
    var banners: [String: DeviceBanner] = [:]
    /// Bluetooth's status for an enabled switch, so Settings redraws when macOS answers.
    var bluetoothStatus = NotchPermissionStatus.notAsked
    /// A request for Bluetooth is waiting for macOS: **Allow…** hides until it ends.
    var requestingBluetooth = false
}
