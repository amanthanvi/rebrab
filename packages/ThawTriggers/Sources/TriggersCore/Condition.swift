//
//  Condition.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

public enum Threshold: String, Codable, CaseIterable, Equatable, Sendable {
    case below
    case above
}

/// The battery's charge is below or above a percentage.
public struct BatteryLevelCondition: Codable, Equatable, Sendable {
    public var threshold: Threshold
    public var percent: Int

    public init(threshold: Threshold = .below, percent: Int = 20) {
        self.threshold = threshold
        self.percent = percent
    }
}

/// Where the Mac gets its power.
public struct PowerCondition: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Equatable, Sendable {
        case onBattery
        case onPower
        case charging
    }

    public var kind: Kind

    public init(kind: Kind = .onBattery) {
        self.kind = kind
    }
}

public struct WiFiCondition: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Equatable, Sendable {
        /// Connected to one of the named networks. Reading the name needs Location access.
        case connectedTo
        /// Connected, with a readable name outside a nonempty list.
        case connectedElsewhere
        /// Any association, including a network whose name macOS withholds.
        case anyNetwork
        /// Wi-Fi is on but connected to no network.
        case notConnected

        public var needsNames: Bool {
            self == .connectedTo || self == .connectedElsewhere
        }
    }

    public var kind: Kind
    public var networks: [String]

    var hasNames: Bool {
        !networks.isEmpty && networks.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    public init(kind: Kind = .connectedTo, networks: [String] = []) {
        self.kind = kind
        self.networks = networks
    }
}

/// The Mac is inside or outside a circle on the map.
public struct PlaceCondition: Codable, Equatable, Sendable {
    public static let radiusRange: ClosedRange<Double> = 50 ... 5000

    public var name: String
    public var latitude: Double
    public var longitude: Double
    /// In meters.
    public var radius: Double
    public var isInside: Bool

    public init(name: String = "", latitude: Double = 0, longitude: Double = 0, radius: Double = 200, isInside: Bool = true) {
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
        self.radius = radius
        self.isInside = isInside
    }

    /// Meters between this place's center and a point, over the sphere.
    public func distance(latitude other: Double, longitude otherLongitude: Double) -> Double {
        let earthRadius = 6_371_000.0
        let phi1 = latitude * .pi / 180
        let phi2 = other * .pi / 180
        let deltaPhi = (other - latitude) * .pi / 180
        let deltaLambda = (otherLongitude - longitude) * .pi / 180
        let a = sin(deltaPhi / 2) * sin(deltaPhi / 2) + cos(phi1) * cos(phi2) * sin(deltaLambda / 2) * sin(deltaLambda / 2)
        return 2 * earthRadius * atan2(a.squareRoot(), (1 - a).squareRoot())
    }
}

/// A window of the day on chosen weekdays, in local time.
public struct ScheduleCondition: Codable, Equatable, Sendable {
    /// Minutes after midnight.
    public var startMinute: Int
    public var endMinute: Int
    /// Calendar weekdays, 1 for Sunday through 7. A window that runs past midnight belongs to the day it starts on.
    public var weekdays: Set<Int>

    public init(startMinute: Int = 9 * 60, endMinute: Int = 17 * 60, weekdays: Set<Int> = Set(1 ... 7)) {
        self.startMinute = startMinute
        self.endMinute = endMinute
        self.weekdays = weekdays
    }
}

/// From one day to another, both included. Either end may be open.
public struct DateRangeCondition: Codable, Equatable, Sendable {
    public var start: Date?
    public var end: Date?

    public init(start: Date? = nil, end: Date? = nil) {
        self.start = start
        self.end = end
    }
}

public struct DisplayCondition: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Equatable, Sendable {
        case connected
        case disconnected
        /// The number of displays, built-in included, is at least or at most `count`.
        case countAtLeast
        case countAtMost
    }

    public var kind: Kind
    /// The display's name; nil for any display that isn't built in.
    public var name: String?
    public var count: Int

    public init(kind: Kind = .connected, name: String? = nil, count: Int = 2) {
        self.kind = kind
        self.name = name
        self.count = count
    }
}

public struct AppCondition: Codable, Equatable, Sendable {
    public var bundleID: String
    public var name: String

    public init(bundleID: String = "", name: String = "") {
        self.bundleID = bundleID
        self.name = name
    }

    /// The name to show for an app picked on disk: the name the Finder shows (localised, and telling
    /// two copies apart as the Finder does), without the ".app" it adds when it shows extensions.
    public static func displayName(finderName: String) -> String {
        let url = URL(filePath: finderName)
        return url.pathExtension.caseInsensitiveCompare("app") == .orderedSame ? url.deletingPathExtension().lastPathComponent : finderName
    }
}

public struct FocusCondition: Codable, Equatable, Sendable {
    public var isOn: Bool

    public init(isOn: Bool = true) {
        self.isOn = isOn
    }
}

/// A script that prints 1, yes or true when the condition holds.
public struct ScriptCondition: Codable, Equatable, Sendable {
    private enum CodingKeys: String, CodingKey { case path, intervalSeconds, timeoutSeconds }

    /// Kept only on the condition edited in the picker, and lost on restore.
    public private(set) var selection: ScriptSelection?
    public var hasCurrentSelection: Bool { selection?.isCurrent(for: path) == true }

    public mutating func chooseFile(_ url: URL) {
        path = url.path
        let canRun = HookScript.appleScriptExtensions.contains(url.pathExtension.lowercased()) || FileManager.default.isExecutableFile(atPath: path)
        selection = canRun ? ScriptSelection(choosing: url) : nil
    }

    public static let intervalRange: ClosedRange<Double> = 5 ... 3600
    public static let timeoutRange: ClosedRange<Double> = 1 ... 10
    /// Output beyond this is cut off, and the script counts as failed.
    public static let outputLimit = 64 * 1024

    public var path: String
    public var intervalSeconds: Double
    public var timeoutSeconds: Double

    public init(path: String = "", intervalSeconds: Double = 60, timeoutSeconds: Double = 5) {
        self.path = path
        self.intervalSeconds = intervalSeconds
        self.timeoutSeconds = timeoutSeconds
    }

    /// What a script's reading is filed under. Two triggers that run one script with different timings
    /// each get their own run and their own reading.
    public var readingKey: String {
        // Keep a restored condition apart from one approved to run, even at identical timings.
        "\(path)|\(clampedInterval)|\(clampedTimeout)|\(selection?.id.uuidString ?? "")"
    }

    public var clampedInterval: Double {
        min(max(intervalSeconds, Self.intervalRange.lowerBound), Self.intervalRange.upperBound)
    }

    public var clampedTimeout: Double {
        min(max(timeoutSeconds, Self.timeoutRange.lowerBound), Self.timeoutRange.upperBound)
    }

    /// Whether a script's output says yes: its first line, trimmed, is 1, yes or true.
    public static func isYes(output: String) -> Bool {
        let firstLine = output.prefix { !$0.isNewline }
        return ["1", "yes", "true"].contains(firstLine.trimmingCharacters(in: .whitespaces).lowercased())
    }
}

/// Time Machine is, or is not, copying a backup.
public struct TimeMachineCondition: Codable, Equatable, Sendable {
    public var isBackingUp: Bool

    public init(isBackingUp: Bool = true) {
        self.isBackingUp = isBackingUp
    }
}

/// The width of the active screen, measured in points.
public struct ScreenWidthCondition: Codable, Equatable, Sendable {
    public static let widthRange: ClosedRange<Double> = 640 ... 16384

    public var minimumWidth: Double

    /// Older settings implicitly meant at least this width.
    public var comparison: Comparison
    public enum Comparison: String, Codable, Sendable {
        case atLeast
        case wider
        case narrower
    }

    public init(minimumWidth: Double = 2560, comparison: Comparison = .atLeast) {
        self.minimumWidth = minimumWidth
        self.comparison = comparison
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            minimumWidth: container.decode(Double.self, forKey: .minimumWidth),
            comparison: container.decodeIfPresent(Comparison.self, forKey: .comparison) ?? .atLeast
        )
    }
}

/// The screen is mirrored to another display, or macOS Screen Sharing has someone viewing it.
public struct ScreenSharingCondition: Codable, Equatable, Sendable {
    public var isSharing: Bool

    public init(isSharing: Bool = true) {
        self.isSharing = isSharing
    }
}

/// An app is using the camera or the microphone. macOS says that something is, never what.
public struct RecordingCondition: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Equatable, Sendable {
        case camera
        case microphone
        case either
    }

    public var kind: Kind

    public init(kind: Kind = .either) {
        self.kind = kind
    }
}

/// A VPN is, or is not, connected.
public struct VPNCondition: Codable, Equatable, Sendable {
    public var isConnected: Bool

    public init(isConnected: Bool = true) {
        self.isConnected = isConnected
    }
}

/// Sound is going out through one chosen device. The device is told apart by its identifier, so a rename doesn't lose it.
public struct AudioOutputCondition: Codable, Equatable, Sendable {
    public var uid: String
    public var name: String

    public init(uid: String = "", name: String = "") {
        self.uid = uid
        self.name = name
    }
}

/// Low Power Mode is on, or the Mac is running hot enough that macOS is slowing it down.
public struct PowerStateCondition: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Equatable, Sendable {
        case lowPowerMode
        /// macOS rates the heat fair or worse.
        case thermalFair
        /// macOS rates the heat serious or worse.
        case thermalSerious
    }

    public var kind: Kind

    public init(kind: Kind = .lowPowerMode) {
        self.kind = kind
    }
}

/// What has to be true for a trigger to act: one reading, or readings combined with all-of and any-of.
public enum Condition: Codable, Equatable, Sendable {
    case batteryLevel(BatteryLevelCondition)
    case power(PowerCondition)
    case wifi(WiFiCondition)
    case place(PlaceCondition)
    case schedule(ScheduleCondition)
    case dateRange(DateRangeCondition)
    case display(DisplayCondition)
    case appRunning(AppCondition)
    case appFrontmost(AppCondition)
    case focus(FocusCondition)
    case script(ScriptCondition)
    case timeMachine(TimeMachineCondition)
    case screenWidth(ScreenWidthCondition)
    case itemImage(ItemImageCondition)
    case screenSharing(ScreenSharingCondition)
    case recording(RecordingCondition)
    case vpn(VPNCondition)
    case audioOutput(AudioOutputCondition)
    case powerState(PowerStateCondition)
    case activeSpace(SpaceCondition)
    case bluetooth(BluetoothCondition)
    case all([Condition])
    case any([Condition])
}
