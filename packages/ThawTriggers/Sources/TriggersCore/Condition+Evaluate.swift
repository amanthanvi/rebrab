//
//  Condition+Evaluate.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension Condition {
    /// Whether the condition holds in this environment. Anything the environment can't say yet is unknown.
    ///
    /// `isActive` says the trigger is acting now. A battery level then has to move two points past its
    /// threshold before it stops matching, so a charge hovering at the line doesn't start and stop it.
    public func evaluate(in environment: TriggerEnvironment, isActive: Bool = false) -> Truth {
        switch self {
        case let .all(parts): Truth.all(parts.map { $0.evaluate(in: environment, isActive: isActive) })
        case let .any(parts): Truth.any(parts.map { $0.evaluate(in: environment, isActive: isActive) })
        default: systemTruth(in: environment, isActive: isActive) ?? worldTruth(in: environment) ?? deviceTruth(in: environment) ?? .unknown
        }
    }

    /// The readings of the Mac itself: power, network, place, Focus and scripts.
    private func systemTruth(in environment: TriggerEnvironment, isActive: Bool) -> Truth? {
        switch self {
        case let .batteryLevel(condition): condition.evaluate(environment.battery, isActive: isActive)
        case let .power(condition): condition.evaluate(environment.battery)
        case let .wifi(condition): condition.evaluate(environment)
        case let .place(condition): condition.evaluate(environment, isActive: isActive)
        case let .focus(condition): condition.evaluate(environment)
        case let .script(condition): condition.evaluate(environment.scripts[condition.readingKey] ?? .notRun)
        default: nil
        }
    }

    /// The readings of the clock, the displays and the apps.
    private func worldTruth(in environment: TriggerEnvironment) -> Truth? {
        switch self {
        case let .itemImage(condition): condition.evaluate(environment)
        case let .schedule(condition): condition.evaluate(environment)
        case let .dateRange(condition): condition.evaluate(environment)
        case let .display(condition): condition.evaluate(environment.displays)
        case let .appRunning(condition): environment.runningApps.map { Truth($0.contains(condition.bundleID)) } ?? .unknown
        case let .appFrontmost(condition): environment.frontmostApp.map { Truth($0 == condition.bundleID) } ?? .unknown
        default: nil
        }
    }

    /// Whether every part is filled in well enough to save.
    public var isValid: Bool {
        switch self {
        case let .batteryLevel(condition): (1 ... 99).contains(condition.percent)
        case .power: true
        case let .wifi(condition):
            !condition.kind.needsNames || condition.hasNames
        case let .place(condition):
            (-90 ... 90).contains(condition.latitude) && (-180 ... 180).contains(condition.longitude)
                && PlaceCondition.radiusRange.contains(condition.radius)
                && !(condition.latitude == 0 && condition.longitude == 0)
        case let .schedule(condition):
            !condition.weekdays.isEmpty && condition.weekdays.isSubset(of: Set(1 ... 7))
                && (0 ..< 1440).contains(condition.startMinute) && (0 ..< 1440).contains(condition.endMinute)
                && condition.startMinute != condition.endMinute
        case let .dateRange(condition):
            switch (condition.start, condition.end) {
            case (nil, nil): false
            case let (start?, end?): start <= end
            default: true
            }
        case let .display(condition):
            switch condition.kind {
            case .connected, .disconnected: condition.name.map { !$0.isEmpty } ?? true
            case .countAtLeast, .countAtMost: (1 ... 16).contains(condition.count)
            }
        case let .appRunning(condition), let .appFrontmost(condition): !condition.bundleID.isEmpty && !condition.name.isEmpty
        case let .itemImage(condition): condition.isValid
        case .focus: true
        case let .script(condition): condition.path.hasPrefix("/")
        case .timeMachine, .screenWidth, .screenSharing, .recording, .vpn, .audioOutput, .powerState, .activeSpace, .bluetooth: deviceIsValid
        case let .all(parts), let .any(parts): !parts.isEmpty && parts.allSatisfy(\.isValid)
        }
    }

    /// The permissions this condition can't be answered without.
    public var requiredPermissions: Set<TriggerPermission> {
        switch self {
        case let .wifi(condition): condition.kind.needsNames ? [.location] : []
        case .place: [.location]
        case .focus: [.focus]
        case .bluetooth: [.bluetooth]
        case let .all(parts), let .any(parts): parts.reduce(into: []) { $0.formUnion($1.requiredPermissions) }
        default: []
        }
    }

    /// Whether a Wi-Fi reading is part of the condition.
    public var usesWiFi: Bool {
        switch self {
        case .wifi: true
        case let .all(parts), let .any(parts): parts.contains(where: \.usesWiFi)
        default: false
        }
    }

    /// The sources that have to run for this condition to be answered.
    public var sources: Set<TriggerSourceKind> {
        switch self {
        case .batteryLevel, .power: [.power]
        case .wifi: [.wifi]
        case .place: [.location]
        case .schedule, .dateRange, .itemImage: []
        case .display: [.displays]
        case .appRunning, .appFrontmost: [.apps]
        case .focus: [.focus]
        case .script: [.scripts]
        case .timeMachine, .screenWidth, .screenSharing, .recording, .vpn, .audioOutput, .powerState, .activeSpace, .bluetooth: deviceSources
        case let .all(parts), let .any(parts): parts.reduce(into: []) { $0.formUnion($1.sources) }
        }
    }

    /// Every script in the condition.
    public var scripts: [ScriptCondition] {
        switch self {
        case let .script(condition): [condition]
        case let .all(parts), let .any(parts): parts.flatMap(\.scripts)
        default: []
        }
    }

    /// The next moment the clock alone changes the answer, so a source can wake the Mac exactly then
    /// and never poll the time.
    public func nextClockChange(after now: Date, calendar: Calendar) -> Date? {
        switch self {
        case let .schedule(condition): condition.nextChange(after: now, calendar: calendar)
        case let .dateRange(condition): condition.nextChange(after: now, calendar: calendar)
        case let .all(parts), let .any(parts): parts.compactMap { $0.nextClockChange(after: now, calendar: calendar) }.min()
        default: nil
        }
    }
}

extension BatteryLevelCondition {
    /// How far past the threshold the level has to go to end a match that began.
    static let hysteresis = 2

    func evaluate(_ reading: BatteryReading, isActive: Bool = false) -> Truth {
        switch reading {
        case .unknown: return .unknown
        case .absent: return .no
        case let .present(level, _, _):
            let margin = isActive ? Self.hysteresis : 0
            return Truth(threshold == .below ? level < percent + margin : level > percent - margin)
        }
    }
}

extension PowerCondition {
    func evaluate(_ reading: BatteryReading) -> Truth {
        switch reading {
        case .unknown: return .unknown
        case .absent: return Truth(kind == .onPower)
        case let .present(_, source, isCharging):
            switch kind {
            case .onBattery: return Truth(source == .battery)
            case .onPower: return Truth(source == .adapter)
            case .charging: return Truth(isCharging)
            }
        }
    }
}

extension WiFiCondition {
    func evaluate(_ environment: TriggerEnvironment) -> Truth {
        switch (kind, environment.wifi) {
        case (_, .unknown): return .unknown
        case (.notConnected, .notConnected), (.anyNetwork, .connected): return .yes
        case (_, .off), (_, .notConnected), (.notConnected, .connected): return .no
        case let (_, .connected(ssid)):
            // Never classify a redacted name or an empty exclusion list as another network.
            guard hasNames, let ssid, !ssid.isEmpty else { return .unknown }
            let matches = networks.contains { $0.utf8.elementsEqual(ssid.utf8) }
            return Truth(kind == .connectedTo ? matches : !matches)
        }
    }
}

extension PlaceCondition {
    func evaluate(_ environment: TriggerEnvironment, isActive: Bool = false) -> Truth {
        guard environment.permission(.location).isGranted,
              case let .fix(latitude, longitude, accuracy) = environment.location
        else { return .unknown }
        let distance = distance(latitude: latitude, longitude: longitude)
        let inside: Bool
        if accuracy <= radius {
            // A fix good enough for the place is taken at its centre, so a small place can be entered.
            inside = distance <= radius
        } else if distance - accuracy > radius {
            // A coarser fix is a circle of doubt. Wholly outside the place is a definite answer, however coarse.
            inside = false
        } else {
            // Across the edge, or around the place, says nothing new: a trigger that is acting keeps acting
            // and one that isn't doesn't start.
            return Truth(isActive)
        }
        return Truth(inside == isInside)
    }
}

extension ScheduleCondition {
    private func minutes(_ date: Date, _ calendar: Calendar) -> Int {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    func evaluate(_ environment: TriggerEnvironment) -> Truth {
        let calendar = environment.calendar
        let weekday = calendar.component(.weekday, from: environment.now)
        let minute = minutes(environment.now, calendar)
        if startMinute < endMinute {
            return Truth(weekdays.contains(weekday) && minute >= startMinute && minute < endMinute)
        }
        let yesterday = weekday == 1 ? 7 : weekday - 1
        return Truth((weekdays.contains(weekday) && minute >= startMinute) || (weekdays.contains(yesterday) && minute < endMinute))
    }

    /// The next start or end of a window that applies, after `now`. Boundaries are wall-clock times, so a
    /// day with 23 or 25 hours moves them as the clock on the wall does. A time that doesn't exist that
    /// day, such as 02:30 when the clocks go forward, falls at the first moment after it.
    func nextChange(after now: Date, calendar: Calendar) -> Date? {
        var moments: [Date] = []
        // Yesterday's window can end today; eight days ahead covers a week of windows plus the one that ends on the day after.
        for offset in -1 ... 8 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: now),
                  weekdays.contains(calendar.component(.weekday, from: day)),
                  let start = wallClock(startMinute, on: day, calendar),
                  let endDay = calendar.date(byAdding: .day, value: startMinute < endMinute ? 0 : 1, to: day),
                  let end = wallClock(endMinute, on: endDay, calendar)
            else { continue }
            moments += [start, end].filter { $0 > now }
        }
        return moments.min()
    }

    /// The moment the wall clock reads `minute` after midnight on the day containing `day`.
    func wallClock(_ minute: Int, on day: Date, _ calendar: Calendar) -> Date? {
        calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: day, matchingPolicy: .nextTime)
    }
}

extension DateRangeCondition {
    func evaluate(_ environment: TriggerEnvironment) -> Truth {
        let calendar = environment.calendar
        if let start, environment.now < calendar.startOfDay(for: start) { return .no }
        if let end, let after = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: end)), environment.now >= after {
            return .no
        }
        return .yes
    }

    func nextChange(after now: Date, calendar: Calendar) -> Date? {
        var moments: [Date] = []
        if let start { moments.append(calendar.startOfDay(for: start)) }
        if let end, let after = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: end)) { moments.append(after) }
        return moments.filter { $0 > now }.min()
    }
}

extension DisplayCondition {
    func evaluate(_ displays: [DisplayReading]?) -> Truth {
        guard let displays else { return .unknown }
        switch kind {
        case .connected, .disconnected:
            let present = displays.contains { display in
                name.map { display.name == $0 } ?? !display.isBuiltIn
            }
            return Truth(present == (kind == .connected))
        case .countAtLeast: return Truth(displays.count >= count)
        case .countAtMost: return Truth(displays.count <= count)
        }
    }
}

extension FocusCondition {
    func evaluate(_ environment: TriggerEnvironment) -> Truth {
        guard environment.permission(.focus).isGranted else { return .unknown }
        switch environment.focus {
        case .unknown: return .unknown
        case .on: return Truth(isOn)
        case .off: return Truth(!isOn)
        }
    }
}

extension ScriptCondition {
    func evaluate(_ reading: ScriptReading) -> Truth {
        switch reading {
        case .notRun, .failed: .unknown
        case .yes: .yes
        case .no: .no
        }
    }
}
