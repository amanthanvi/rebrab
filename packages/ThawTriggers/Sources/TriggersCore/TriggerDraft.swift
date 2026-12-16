//
//  TriggerDraft.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// The kinds of condition the editor offers, in the order it lists them.
public enum ConditionKind: String, CaseIterable, Identifiable, Sendable {
    case batteryLevel
    case power
    case wifi
    case place
    case schedule
    case dateRange
    case display
    case appRunning
    case appFrontmost
    case focus
    case script
    case timeMachine
    case screenWidth
    case itemImage
    case screenSharing
    case recording
    case vpn
    case audioOutput
    case powerState
    case activeSpace
    case bluetooth

    public var id: String {
        rawValue
    }

    public var title: String {
        switch self {
        case .batteryLevel: String(localized: "Battery level")
        case .power: String(localized: "Power source")
        case .wifi: String(localized: "Wi-Fi network")
        case .place: String(localized: "Place")
        case .schedule: String(localized: "Time of day")
        case .dateRange: String(localized: "Dates")
        case .display: String(localized: "Displays")
        case .appRunning: String(localized: "App is running")
        case .appFrontmost: String(localized: "App is in front")
        case .focus: String(localized: "Focus")
        case .script: String(localized: "Script")
        case .timeMachine: String(localized: "Time Machine")
        case .itemImage: String(localized: "Menu bar icon")
        case .screenWidth: String(localized: "Screen width")
        case .screenSharing: String(localized: "Screen sharing or mirroring")
        case .recording: String(localized: "Camera or microphone")
        case .vpn: String(localized: "VPN")
        case .audioOutput: String(localized: "Sound output")
        case .powerState: String(localized: "Low Power Mode or heat")
        case .activeSpace: String(localized: "Desktop (Space)")
        case .bluetooth: String(localized: "Bluetooth device")
        }
    }

    /// A new condition of this kind with its usual settings. It is not valid until what it needs is filled in.
    public var condition: Condition {
        switch self {
        case .batteryLevel: .batteryLevel(BatteryLevelCondition())
        case .power: .power(PowerCondition())
        case .wifi: .wifi(WiFiCondition())
        case .place: .place(PlaceCondition())
        case .schedule: .schedule(ScheduleCondition())
        case .dateRange: .dateRange(DateRangeCondition(start: Calendar.current.startOfDay(for: .now)))
        case .display: .display(DisplayCondition())
        case .appRunning: .appRunning(AppCondition())
        case .appFrontmost: .appFrontmost(AppCondition())
        case .focus: .focus(FocusCondition())
        case .script: .script(ScriptCondition())
        case .timeMachine: .timeMachine(TimeMachineCondition())
        case .screenWidth: .screenWidth(ScreenWidthCondition())
        case .itemImage: .itemImage(ItemImageCondition())
        case .screenSharing: .screenSharing(ScreenSharingCondition())
        case .recording: .recording(RecordingCondition())
        case .vpn: .vpn(VPNCondition())
        case .audioOutput: .audioOutput(AudioOutputCondition())
        case .powerState: .powerState(PowerStateCondition())
        case .activeSpace: .activeSpace(SpaceCondition())
        case .bluetooth: .bluetooth(BluetoothCondition())
        }
    }

    /// Nil for a combination, which isn't one reading.
    public init?(_ condition: Condition) {
        guard let kind = Self.systemKind(condition) ?? Self.worldKind(condition) ?? Self.deviceKind(condition) else { return nil }
        self = kind
    }

    private static func systemKind(_ condition: Condition) -> ConditionKind? {
        switch condition {
        case .batteryLevel: .batteryLevel
        case .power: .power
        case .wifi: .wifi
        case .place: .place
        case .focus: .focus
        case .script: .script
        default: nil
        }
    }

    private static func deviceKind(_ condition: Condition) -> ConditionKind? {
        switch condition {
        case .timeMachine: .timeMachine
        case .screenWidth: .screenWidth
        case .screenSharing: .screenSharing
        case .recording: .recording
        case .vpn: .vpn
        case .audioOutput: .audioOutput
        case .powerState: .powerState
        case .activeSpace: .activeSpace
        case .bluetooth: .bluetooth
        default: nil
        }
    }

    private static func worldKind(_ condition: Condition) -> ConditionKind? {
        switch condition {
        case .schedule: .schedule
        case .dateRange: .dateRange
        case .display: .display
        case .itemImage: .itemImage
        case .appRunning: .appRunning
        case .appFrontmost: .appFrontmost
        default: nil
        }
    }
}

extension TriggerDraft: Identifiable {}

/// What the editor changes before it saves: one trigger, with its conditions as a flat list and its
/// actions as one setting each.
public struct TriggerDraft: Equatable, Sendable {
    public enum Combine: String, CaseIterable, Identifiable, Sendable {
        case all
        case any

        public var id: String {
            rawValue
        }
    }

    public struct Row: Equatable, Identifiable, Sendable {
        public var id = UUID()
        public var condition: Condition

        public init(condition: Condition) {
            self.condition = condition
        }

        /// A row holding a combination of its own, which the editor shows but doesn't edit.
        public var isNested: Bool {
            ConditionKind(condition) == nil
        }
    }

    public var id: UUID
    public var name: String
    public var isEnabled: Bool
    public var delaySeconds: Double
    public var combine: Combine
    public var rows: [Row]
    public var showHiddenSection: Bool
    public var app: AppCondition?
    public var items: [ItemTarget]
    public var profile: (id: UUID, name: String)?
    public var restorePrevious: Bool
    public var revealDuration: RevealDuration
    public var cooldownSeconds: Double

    public static func == (lhs: TriggerDraft, rhs: TriggerDraft) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name && lhs.isEnabled == rhs.isEnabled && lhs.delaySeconds == rhs.delaySeconds
            && lhs.combine == rhs.combine && lhs.rows == rhs.rows && lhs.showHiddenSection == rhs.showHiddenSection
            && lhs.app == rhs.app && lhs.items == rhs.items && lhs.profile?.id == rhs.profile?.id
            && lhs.profile?.name == rhs.profile?.name && lhs.restorePrevious == rhs.restorePrevious
            && lhs.revealDuration == rhs.revealDuration && lhs.cooldownSeconds == rhs.cooldownSeconds
    }

    /// A new trigger: one battery condition, which shows the hidden section.
    public init() {
        id = UUID()
        name = ""
        isEnabled = true
        delaySeconds = 0
        combine = .all
        rows = [Row(condition: ConditionKind.batteryLevel.condition)]
        showHiddenSection = true
        items = []
        restorePrevious = true
        revealDuration = .untilClears
        cooldownSeconds = 0
    }

    public init(_ trigger: Trigger) {
        id = trigger.id
        name = trigger.name
        isEnabled = trigger.isEnabled
        delaySeconds = trigger.delaySeconds
        (combine, rows) = Self.split(trigger.condition)
        showHiddenSection = false
        items = []
        restorePrevious = true
        revealDuration = trigger.revealDuration
        cooldownSeconds = trigger.cooldownSeconds
        for action in trigger.actions {
            apply(action)
        }
    }

    private static func split(_ condition: Condition) -> (Combine, [Row]) {
        switch condition {
        case let .all(parts): (.all, parts.map(Row.init))
        case let .any(parts): (.any, parts.map(Row.init))
        case let condition: (.all, [Row(condition: condition)])
        }
    }

    private mutating func apply(_ action: TriggerAction) {
        switch action {
        case .showHiddenSection: showHiddenSection = true
        case let .showApp(bundleID, name): app = AppCondition(bundleID: bundleID, name: name)
        case let .showItems(targets): items = targets
        case let .switchProfile(profileID, name, restore):
            profile = (profileID, name)
            restorePrevious = restore
        }
    }

    public var condition: Condition {
        rows.count == 1 ? rows[0].condition : (combine == .all ? .all(rows.map(\.condition)) : .any(rows.map(\.condition)))
    }

    public var actions: [TriggerAction] {
        var actions: [TriggerAction] = []
        if showHiddenSection { actions.append(.showHiddenSection) }
        if let app { actions.append(.showApp(bundleID: app.bundleID, name: app.name)) }
        if !items.isEmpty { actions.append(.showItems(items)) }
        if let profile { actions.append(.switchProfile(profileID: profile.id, name: profile.name, restorePrevious: restorePrevious)) }
        return actions
    }

    public var trigger: Trigger {
        Trigger(
            id: id,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            isEnabled: isEnabled,
            condition: condition,
            actions: actions,
            delaySeconds: delaySeconds,
            revealDuration: revealDuration,
            cooldownSeconds: cooldownSeconds
        )
    }

    public var isValid: Bool {
        !rows.isEmpty && trigger.isValid
    }

    /// The permissions the conditions need, for the editor to explain before the trigger is saved.
    public var requiredPermissions: Set<TriggerPermission> {
        rows.reduce(into: []) { $0.formUnion($1.condition.requiredPermissions) }
    }
}
