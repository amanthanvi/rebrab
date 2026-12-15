//
//  LegacyAppRunningTrigger.swift
//  Project: Rebrab
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

/// The "when an app runs" rule as Thaw 3 and Rebrab's first builds saved it under
/// `AppRunningTriggersV1`. It is only read now, to bring those rules into ``Trigger``.
public struct AppRunningTrigger: Codable, Equatable, Identifiable, Sendable {
    public struct Target: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var name: String

        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    public var id = UUID()
    public var appBundleID = ""
    public var appName = ""
    public var targets: [Target] = []
    public var isEnabled = true

    public init(id: UUID = UUID(), appBundleID: String = "", appName: String = "", targets: [Target] = [], isEnabled: Bool = true) {
        self.id = id
        self.appBundleID = appBundleID
        self.appName = appName
        self.targets = targets
        self.isEnabled = isEnabled
    }

    public var isValid: Bool {
        !appBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !targets.isEmpty
            && targets.allSatisfy { !$0.id.isEmpty && !$0.name.isEmpty }
            && Set(targets.map(\.id)).count == targets.count
    }

    /// The same rule as a trigger: the app running is the condition, showing the items its action.
    public var trigger: Trigger {
        Trigger(
            id: id,
            isEnabled: isEnabled,
            condition: .appRunning(AppCondition(bundleID: appBundleID, name: appName)),
            actions: [.showItems(targets.map { ItemTarget(id: $0.id, name: $0.name) })]
        )
    }
}
