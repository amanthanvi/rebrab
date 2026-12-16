//
//  TriggerDescriptions.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension Condition {
    /// A sentence fragment saying what the condition is, such as "Battery is below 20%".
    public func summary(calendar: Calendar = .current) -> String {
        switch self {
        case let .all(parts): parts.map { $0.summary(calendar: calendar) }.formatted(.list(type: .and))
        case let .any(parts): parts.map { $0.summary(calendar: calendar) }.formatted(.list(type: .or))
        default: systemSummary ?? worldSummary(calendar: calendar) ?? deviceSummary ?? ""
        }
    }

    private var systemSummary: String? {
        switch self {
        case let .batteryLevel(condition): condition.summary
        case let .power(condition): condition.summary
        case let .wifi(condition): condition.summary
        case let .place(condition): condition.summary
        case let .focus(condition): condition.summary
        case let .script(condition): String(localized: "Script \((condition.path as NSString).lastPathComponent) says yes")
        default: nil
        }
    }

    private func worldSummary(calendar: Calendar) -> String? {
        switch self {
        case let .schedule(condition): condition.summary(calendar: calendar)
        case let .dateRange(condition): condition.summary(calendar: calendar)
        case let .display(condition): condition.summary
        case let .itemImage(condition): condition.summary
        case let .appRunning(condition): String(localized: "\(condition.name) is running")
        case let .appFrontmost(condition): String(localized: "\(condition.name) is in front")
        default: nil
        }
    }
}

extension Condition {
    private var deviceSummary: String? {
        switch self {
        case let .timeMachine(condition): condition.summary
        case let .screenWidth(condition): condition.summary
        case let .screenSharing(condition): condition.summary
        case let .recording(condition): condition.kind.summary
        case let .vpn(condition): condition.summary
        case let .audioOutput(condition): condition.summary
        case let .powerState(condition): condition.kind.summary
        case let .activeSpace(condition): condition.summary
        case let .bluetooth(condition): condition.summary
        default: nil
        }
    }
}

extension TimeMachineCondition {
    var summary: String {
        if isBackingUp { return String(localized: "Time Machine is backing up") }
        return String(localized: "Time Machine is not backing up")
    }
}

extension ScreenWidthCondition {
    var summary: String {
        guard Self.widthRange.contains(minimumWidth) else { return String(localized: "Choose a valid screen width") }
        return switch comparison {
        case .atLeast: String(localized: "The active screen is at least \(Int(minimumWidth)) points wide")
        case .wider: String(localized: "The active screen is wider than \(Int(minimumWidth)) points")
        case .narrower: String(localized: "The active screen is narrower than \(Int(minimumWidth)) points")
        }
    }
}

extension ScreenSharingCondition {
    var summary: String {
        if isSharing { return String(localized: "The screen is shared or mirrored") }
        return String(localized: "The screen is not shared or mirrored")
    }
}

extension VPNCondition {
    var summary: String {
        if isConnected { return String(localized: "A VPN is connected") }
        return String(localized: "No VPN is connected")
    }
}

extension AudioOutputCondition {
    var summary: String {
        String(localized: "Sound plays through \(name)")
    }
}

extension RecordingCondition.Kind {
    var summary: String {
        switch self {
        case .camera: String(localized: "The camera is in use")
        case .microphone: String(localized: "The microphone is in use")
        case .either: String(localized: "The camera or the microphone is in use")
        }
    }
}

extension PowerStateCondition.Kind {
    var summary: String {
        switch self {
        case .lowPowerMode: String(localized: "Low Power Mode is on")
        case .thermalFair: String(localized: "The Mac is running warm")
        case .thermalSerious: String(localized: "The Mac is running hot")
        }
    }
}

extension BatteryLevelCondition {
    var summary: String {
        if threshold == .below {
            return String(localized: "Battery is below \(percent)%")
        }
        return String(localized: "Battery is above \(percent)%")
    }
}

extension PowerCondition {
    var summary: String {
        switch kind {
        case .onBattery: String(localized: "Running on battery")
        case .onPower: String(localized: "Plugged in")
        case .charging: String(localized: "Battery is charging")
        }
    }
}

extension WiFiCondition {
    var summary: String {
        switch kind {
        case .notConnected: String(localized: "Not connected to Wi-Fi")
        case .anyNetwork: String(localized: "Connected to any Wi-Fi network")
        case .connectedElsewhere: String(localized: "Connected to Wi-Fi other than \(networks.formatted(.list(type: .or)))")
        case .connectedTo: String(localized: "Connected to \(networks.formatted(.list(type: .or)))")
        }
    }
}

extension FocusCondition {
    var summary: String {
        if isOn {
            return String(localized: "A Focus is on")
        }
        return String(localized: "No Focus is on")
    }
}

extension PlaceCondition {
    var summary: String {
        if name.isEmpty {
            return isInside ? String(localized: "Inside the chosen place") : String(localized: "Away from the chosen place")
        }
        return isInside ? String(localized: "At \(name)") : String(localized: "Away from \(name)")
    }
}

extension ScheduleCondition {
    func summary(calendar: Calendar) -> String {
        func time(_ minute: Int) -> String {
            let reference = Date(timeIntervalSince1970: 1_800_000_000)
            let date = calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: reference) ?? reference
            return date.formatted(.dateTime.hour().minute().locale(calendar.locale ?? .current))
        }
        let window = String(localized: "\(time(startMinute)) to \(time(endMinute))")
        guard weekdays != Set(1 ... 7) else { return window }
        let symbols = calendar.shortWeekdaySymbols
        let days = weekdays.sorted { ($0 - calendar.firstWeekday + 7) % 7 < ($1 - calendar.firstWeekday + 7) % 7 }
            .compactMap { symbols.indices.contains($0 - 1) ? symbols[$0 - 1] : nil }
        return String(localized: "\(days.formatted(.list(type: .and))), \(window)")
    }
}

extension DateRangeCondition {
    func summary(calendar _: Calendar) -> String {
        switch (start, end) {
        case let (start?, end?):
            String(localized: "From \(start.formatted(date: .abbreviated, time: .omitted)) to \(end.formatted(date: .abbreviated, time: .omitted))")
        case let (start?, nil): String(localized: "From \(start.formatted(date: .abbreviated, time: .omitted))")
        case let (nil, end?): String(localized: "Until \(end.formatted(date: .abbreviated, time: .omitted))")
        case (nil, nil): String(localized: "Any date")
        }
    }
}

extension DisplayCondition {
    var summary: String {
        switch kind {
        case .connected:
            if let name { String(localized: "\(name) is connected") } else { String(localized: "An external display is connected") }
        case .disconnected:
            if let name { String(localized: "\(name) is not connected") } else { String(localized: "No external display is connected") }
        case .countAtLeast: String(localized: "\(count) or more displays are connected")
        case .countAtMost: String(localized: "\(count) or fewer displays are connected")
        }
    }
}

extension TriggerAction {
    public var summary: String {
        switch self {
        case .showHiddenSection: String(localized: "Show the hidden section")
        case let .showApp(_, name): String(localized: "Show \(name)'s menu bar items")
        case let .showItems(targets): String(localized: "Show \(targets.map(\.name).formatted(.list(type: .and)))")
        case let .switchProfile(_, name, restore):
            if restore { String(localized: "Switch to \(name), then back") } else { String(localized: "Switch to \(name)") }
        }
    }
}

extension Trigger {
    /// The name the user gave it, or what it does when.
    public func title(calendar: Calendar = .current) -> String {
        name.isEmpty ? condition.summary(calendar: calendar) : name
    }

    /// What a line of Recent Activity calls the trigger: the name the user gave it, never its condition, which can
    /// hold a network, place, device or app name.
    public var activityTitle: String {
        name.isEmpty ? String(localized: "A trigger") : name
    }

    public var actionSummary: String {
        actions.map(\.summary).formatted(.list(type: .and))
    }

    /// How long it keeps things shown and its cooldown, when either is not the plain default; nil otherwise.
    public var timingSummary: String? {
        var parts: [String] = []
        if holdsItems, revealDuration != .untilClears {
            parts.append(revealDuration.summary)
        }
        if cooldownSeconds > 0 {
            parts.append(String(localized: "Cooldown \(Int(cooldownSeconds)) seconds"))
        }
        return parts.isEmpty ? nil : parts.formatted(.list(type: .and))
    }
}

extension PermissionState {
    public var title: String {
        switch self {
        case .notDetermined: String(localized: "Not asked yet")
        case .granted: String(localized: "Allowed")
        case .denied: String(localized: "Not allowed")
        case .unavailable: String(localized: "Not available on this Mac")
        }
    }
}

extension TriggerPermission {
    public var title: String {
        switch self {
        case .location: String(localized: "Location")
        case .focus: String(localized: "Focus status")
        case .bluetooth: String(localized: "Bluetooth")
        }
    }

    /// Why Rebrab asks, shown before it does.
    public var reason: String {
        switch self {
        case .location:
            String(localized: "macOS shows a Wi-Fi network's name, and where the Mac is, only to apps allowed to use Location Services.")
        case .focus:
            String(localized: "macOS tells an app whether a Focus is on only after you allow it. It never says which Focus.")
        case .bluetooth:
            String(localized: "macOS tells an app which Bluetooth devices are connected only after you allow it.")
        }
    }
}
