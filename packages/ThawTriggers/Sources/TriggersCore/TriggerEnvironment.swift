//
//  TriggerEnvironment.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// A permission a trigger can need. Each is requested only when a trigger that needs it is saved.
public enum TriggerPermission: String, Codable, CaseIterable, Hashable, Sendable {
    /// Reading the Wi-Fi network's name and the Mac's place both need it.
    case location
    /// Reading whether a Focus is on.
    case focus
    /// Reading which Bluetooth devices are connected.
    case bluetooth
}

public enum PermissionState: String, Codable, Equatable, Sendable {
    case notDetermined
    case granted
    case denied
    /// Not usable on this Mac, such as a Mac with parental or device management in the way.
    case unavailable

    public var isGranted: Bool {
        self == .granted
    }
}

public enum PowerSource: String, Codable, Equatable, Sendable {
    case battery
    case adapter
}

/// What the power source reports.
public enum BatteryReading: Equatable, Sendable {
    /// Not read yet.
    case unknown
    /// A Mac without a battery, always on wall power.
    case absent
    case present(level: Int, source: PowerSource, isCharging: Bool)
}

public enum WiFiReading: Equatable, Sendable {
    case unknown
    /// The Wi-Fi radio is off or the Mac has none.
    case off
    case notConnected
    /// Connected; the name is nil while macOS withholds it for want of Location access.
    case connected(ssid: String?)
}

public enum LocationReading: Equatable, Sendable {
    case unknown
    case fix(latitude: Double, longitude: Double, accuracy: Double)
}

public struct DisplayReading: Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var isBuiltIn: Bool

    public init(id: String, name: String, isBuiltIn: Bool) {
        self.id = id
        self.name = name
        self.isBuiltIn = isBuiltIn
    }
}

public enum FocusReading: Equatable, Sendable {
    /// Not readable: not allowed, or not read yet.
    case unknown
    case off
    /// Some Focus is on. macOS says no more than that.
    case on
}

/// The sound output macOS is using now.
public struct AudioOutputReading: Equatable, Sendable {
    public var uid: String
    public var name: String

    public init(uid: String, name: String) {
        self.uid = uid
        self.name = name
    }
}

/// How hot macOS says the Mac is running.
public enum ThermalReading: Int, Comparable, Equatable, Sendable {
    case nominal
    case fair
    case serious
    case critical

    public static func < (lhs: ThermalReading, rhs: ThermalReading) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// The outcome of the last run of a script trigger's script.
public enum ScriptReading: Equatable, Sendable {
    case notRun
    case yes
    case no
    case failed
}

/// The connected paired Bluetooth devices as keyed hashes, with the ID of the key that made them.
public struct BluetoothReading: Equatable, Sendable {
    public var keyID: String
    public var hashes: Set<String>

    public init(keyID: String, hashes: Set<String>) {
        self.keyID = keyID
        self.hashes = hashes
    }
}

/// Everything the conditions look at, as one value. Sources fill it in as the system reports
/// changes; nothing here reads the system, so tests build it by hand.
public struct TriggerEnvironment: Equatable, Sendable {
    public var now: Date
    public var calendar: Calendar
    public var battery: BatteryReading = .unknown
    public var wifi: WiFiReading = .unknown
    public var location: LocationReading = .unknown
    /// Nil until the display list is read.
    public var displays: [DisplayReading]?
    /// Nil until the running apps are read.
    public var runningApps: Set<String>?
    public var frontmostApp: String?
    public var focus: FocusReading = .unknown
    /// By script path.
    public var scripts: [String: ScriptReading] = [:]
    public var permissions: [TriggerPermission: PermissionState] = [:]
    /// Each of these is nil until its source has read it.
    public var isTimeMachineBackingUp: Bool?
    /// Width in points of the display the menu bar is active on.
    public var activeScreenWidth: Double?
    var itemImages: [String: ItemImageReading] = [:]
    /// Icon age advances with elapsed time, independently of the calendar source.
    var imageDate: Date?
    public var isMirroring: Bool?
    public var isCameraInUse: Bool?
    public var isMicrophoneInUse: Bool?
    public var isVPNConnected: Bool?
    public var audioOutput: AudioOutputReading?
    public var isLowPowerMode: Bool?
    public var thermal: ThermalReading?
    /// The desktops Rebrab reported; nil until it has, and again once no trigger needs them.
    public var spaces: SpacesReading?
    /// The paired Bluetooth devices that are connected, as hashes, nil until read. No address is ever in it.
    public var connectedBluetooth: BluetoothReading?

    public init(now: Date = .now, calendar: Calendar = .current) {
        self.now = now
        self.calendar = calendar
    }

    public func permission(_ permission: TriggerPermission) -> PermissionState {
        permissions[permission] ?? .notDetermined
    }
}

/// A kind of system source a trigger needs running. Sources run only while an enabled trigger needs them.
public enum TriggerSourceKind: String, CaseIterable, Hashable, Sendable {
    case power
    case wifi
    case location
    case displays
    case apps
    case focus
    case scripts
    case timeMachine
    case activeScreen
    case recording
    case vpn
    case audio
    case powerState
    case space
    case bluetooth
}
