//
//  Bartender7Triggers.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

typealias Bartender7TriggerDraft = ImportedTriggerDraft

/// Reads older app, power and Wi-Fi rules and version 1 of the macOS 27 trigger document.
/// Each accepted rule becomes one disabled draft. An unsupported condition or item rejects the whole rule.
nonisolated struct Bartender7TriggerReader {
    private(set) var drafts: [Bartender7TriggerDraft] = []
    private(set) var report = Bartender7ImportReport()

    private let knownBundleIDs: Set<String>
    private let appName: (String) -> String
    private let profiles: [UUID: Profile]
    private var signatures = Set<ImportedTriggerDraft.Signature>()

    /// The most triggers read from each store.
    static let maxTriggers = 200

    init(
        knownBundleIDs: Set<String>,
        appName: @escaping (String) -> String,
        layouts: [Bartender7Layout] = [],
        entries: [ProfileExportEntry] = []
    ) {
        self.knownBundleIDs = knownBundleIDs
        self.appName = appName
        // Only a unique preset among the layouts actually being imported has a destination.
        let pairs = zip(layouts, entries).compactMap { layout, entry -> (UUID, Profile)? in
            guard layout.format == .preset, let id = UUID(uuidString: layout.id) else { return nil }
            return (id, entry.profile)
        }
        profiles = Dictionary(grouping: pairs, by: { $0.0 }).compactMapValues { $0.count == 1 ? $0.first?.1 : nil }
    }

    mutating func read(domain: [String: Any]) {
        if let value = domain["TriggerSettings"] {
            readLegacyStore(value)
        }
        if let value = domain["GoldenGateTriggerDocument"] {
            readDocument(value)
        }
    }

    // MARK: Bartender 5 and 6 style

    private mutating func readLegacyStore(_ value: Any) {
        guard let legacy = Bartender7Values.dictionary(value), legacy.count <= Bartender7Values.maxListCount else {
            report.notImported(.triggers, "TriggerSettings", reason: .unreadable)
            return
        }
        for key in legacy.keys.sorted().prefix(Self.maxTriggers) {
            readLegacy(Bartender7Values.dictionary(legacy[key]) ?? [:], key: key)
        }
        if legacy.count > Self.maxTriggers {
            report.notImported(.triggers, "TriggerSettings", reason: .triggerLimit)
        }
    }

    private mutating func readLegacy(_ trigger: [String: Any], key: String) {
        let name = Self.triggerName(Self.name(trigger["name"]) ?? Self.name(key))
        if trigger["profileToActivate"] != nil {
            report.notImported(.triggers, name, reason: .triggerProfile)
            return
        }
        let types = (Bartender7Values.array(trigger["type"]) as? [String]) ?? []
        if types == ["Script"] {
            report.notImported(.triggers, name, reason: .scripts)
            return
        }
        let specific = Bartender7Values.dictionary(trigger["triggerSpecificDict"]) ?? [:]
        let supported: Set<String> = [
            "id", "name", "description", "isSpecial", "icon", "type", "isActive", "isEnabled", "checkInterval",
            "triggerSpecificDict", "menuBarItemsToActivate",
        ]
        guard trigger.keys.allSatisfy(supported.contains),
              types.count == 1, let type = types.first,
              specific.count <= ImportedTriggerDraftLimits.maximumConditions,
              let condition = legacyCondition(type, specific: specific)
        else {
            let labels = types.prefix(4).compactMap { Self.name($0) }.joined(separator: ", ")
            report.notImported(.triggers, .init(id: "\(name.id) (\(labels))", caption: "\(name.displayName) (\(labels))"), reason: .triggerKind)
            return
        }
        let items = Bartender7Values.dictionary(trigger["menuBarItemsToActivate"]) ?? [:]
        guard items.count <= ImportedTriggerDraftLimits.maximumItems else {
            report.notImported(.triggers, name, reason: .triggerShape)
            return
        }
        let targets = items.keys.sorted().compactMap { target(key: $0, name: Bartender7Values.string(items[$0])) }
        addItems(name: name, combination: .all, conditions: [condition], targets: targets, count: items.count)
    }

    private static let legacyPower: [String: ImportedTriggerDraft.Condition] = [
        "OnBatteryPower": .onBatteryPower, "OnACPower": .onExternalPower, "Charging": .charging,
    ]

    private func legacyCondition(_ type: String, specific: [String: Any]) -> ImportedTriggerDraft.Condition? {
        switch type {
        case "App":
            return appCondition(specific)
        case "Battery":
            // The older editor keeps the slider value even when watching the
            // power source, independent of charge.
            guard specific.keys.allSatisfy({ $0 == "Battery-When" || $0 == "Battery-percentage" }) else { return nil }
            if let saved = specific["Battery-percentage"] {
                guard let percent = Bartender7Values.integer(saved), (0 ... 100).contains(percent) else { return nil }
            }
            return (specific["Battery-When"] as? String).flatMap { Self.legacyPower[$0] }
        case "WiFi":
            guard specific.count == 1, specific["ShowOn"] as? String == "AllDisconnected" else { return nil }
            return .wifiDisconnected
        default:
            return nil
        }
    }

    private func appCondition(_ specific: [String: Any]) -> ImportedTriggerDraft.Condition? {
        guard specific.count == 2,
              let id = Bartender7Values.string(specific["App-BundleID"] ?? specific["AppBundleIdentifier"]),
              Bartender7Values.isBundleID(id)
        else { return nil }
        switch Bartender7Values.string(specific["App-When"] ?? specific["When"]) {
        case "Running", "IsRunning", "Launched", "Open": return .appRunning(bundleID: id, name: appName(id))
        case "Focused", "Frontmost": return .appFrontmost(bundleID: id, name: appName(id))
        default: return nil
        }
    }

    // MARK: macOS 27 style

    private mutating func readDocument(_ value: Any) {
        guard let document = Bartender7Values.dictionary(value),
              Bartender7Values.integer(document["schemaVersion"]) == 1,
              let triggers = Bartender7Values.array(document["triggers"])
        else {
            report.notImported(.triggers, "GoldenGateTriggerDocument", reason: .unreadable)
            return
        }
        for raw in triggers.prefix(Self.maxTriggers) {
            guard let trigger = raw as? [String: Any] else {
                report.notImported(.triggers, .literal("Trigger"), reason: .unreadable)
                continue
            }
            readTrigger(trigger)
        }
        if triggers.count > Self.maxTriggers {
            report.notImported(.triggers, "GoldenGateTriggerDocument", reason: .triggerLimit)
        }
    }

    private mutating func readTrigger(_ trigger: [String: Any]) {
        let name = Self.triggerName(Self.name(trigger["name"]))
        let supported: Set<String> = ["id", "name", "isEnabled", "checkInterval", "conditions", "combination", "action", "restorationPolicy"]
        guard trigger.keys.allSatisfy(supported.contains),
              let raw = trigger["conditions"] as? [Any], (1 ... ImportedTriggerDraftLimits.maximumConditions).contains(raw.count),
              let combination = Self.combination(trigger["combination"], count: raw.count),
              let action = Self.taggedCase(trigger["action"])
        else {
            report.notImported(.triggers, name, reason: .triggerKind)
            return
        }
        let conditions = raw.compactMap(condition)
        guard conditions.count == raw.count else {
            report.notImported(.triggers, name, reason: .triggerKind)
            return
        }
        switch action.tag {
        case "showItems":
            guard action.fields.count == 1, let rawKeys = action.fields["stableKeys"] as? [Any],
                  rawKeys.count <= ImportedTriggerDraftLimits.maximumItems, let keys = rawKeys as? [String]
            else {
                report.notImported(.triggers, name, reason: .triggerShape)
                return
            }
            let targets = keys.compactMap { target(key: $0, name: nil) }
            addItems(name: name, combination: combination, conditions: conditions, targets: targets, count: keys.count)
        case "activateProfile":
            guard action.fields.count == 1, let id = action.fields["profileID"] as? String,
                  let uuid = UUID(uuidString: id), let profile = profiles[uuid],
                  let policy = Self.choice(trigger["restorationPolicy"]), ["restorePrevious", "keepApplied"].contains(policy)
            else {
                report.notImported(.triggers, name, reason: .triggerProfile)
                return
            }
            // This is the export entry's temporary ID. The write replaces it with the actual saved profile's ID.
            let action = ImportedTriggerDraft.Action.switchProfile(profileID: profile.id, name: profile.name, restorePrevious: policy == "restorePrevious")
            addDraft(.init(combination: combination, conditions: conditions, action: action), name: name)
        default:
            report.notImported(.triggers, name, reason: .triggerKind)
        }
    }

    private static let powerOrWiFi: [String: ImportedTriggerDraft.Condition] = [
        "onBatteryPower": .onBatteryPower, "onExternalPower": .onExternalPower,
        "charging": .charging, "wifiDisconnected": .wifiDisconnected,
    ]

    private func condition(_ raw: Any) -> ImportedTriggerDraft.Condition? {
        guard let fields = raw as? [String: Any], fields.count <= 2,
              fields.keys.allSatisfy({ $0 == "id" || $0 == "configuration" }),
              let config = Self.taggedCase(fields["configuration"])
        else { return nil }
        switch config.tag {
        case "appRunning", "appFrontmost":
            guard config.fields.count == 1, let id = config.fields["bundleIdentifier"] as? String,
                  Bartender7Values.isBundleID(id)
            else { return nil }
            return config.tag == "appRunning" ? .appRunning(bundleID: id, name: appName(id)) : .appFrontmost(bundleID: id, name: appName(id))
        case "batteryLevel":
            guard config.fields.count == 2, let percent = Bartender7Values.integer(config.fields["percentage"]),
                  (1 ... 99).contains(percent), let tag = Self.choice(config.fields["comparison"]),
                  let comparison = ImportedTriggerDraft.Comparison(rawValue: tag)
            else { return nil }
            return .batteryLevel(comparison: comparison, percent: percent)
        default: return config.fields.isEmpty ? Self.powerOrWiFi[config.tag] : nil
        }
    }

    private static func combination(_ value: Any?, count: Int) -> ImportedTriggerDraft.Combination? {
        if value == nil, count == 1 { return .all }
        guard let tag = choice(value) else { return nil }
        return ImportedTriggerDraft.Combination(rawValue: tag)
    }

    private static func choice(_ value: Any?) -> String? {
        guard let choice = taggedCase(value), choice.fields.isEmpty else { return nil }
        return choice.tag
    }

    /// Swift's coding of an enum case with values, or a bare string for a case without values.
    static func taggedCase(_ value: Any?) -> (tag: String, fields: [String: Any])? {
        if let tag = Bartender7Values.string(value) {
            return (tag, [:])
        }
        guard let dictionary = Bartender7Values.dictionary(value), dictionary.count == 1,
              let only = dictionary.first, let fields = only.value as? [String: Any]
        else { return nil }
        return (only.key, fields)
    }
}

// MARK: - Drafts

nonisolated extension Bartender7TriggerReader {
    private static func triggerName(_ value: String?) -> Bartender7ImportReport.Subject {
        guard let value else { return .literal("Trigger") }
        return .init(id: value, caption: nil)
    }

    private static func name(_ raw: Any?) -> String? {
        guard let value = Bartender7Values.string(raw), ImportedTriggerDraftLimits.isName(value) else { return nil }
        return value
    }

    private func target(key: String, name: String?) -> Bartender7TriggerDraft.Target? {
        guard key.unicodeScalars.count <= 512 else { return nil }
        let parsed = Bartender7ItemKey.parse(key, knownBundleIDs: knownBundleIDs)
        guard let identifier = parsed.rebrabIdentifier, case let .item(_, title) = parsed else { return nil }
        return Bartender7TriggerDraft.Target(id: identifier, name: name ?? title)
    }

    private mutating func addItems(
        name: Bartender7ImportReport.Subject,
        combination: ImportedTriggerDraft.Combination,
        conditions: [ImportedTriggerDraft.Condition],
        targets: [Bartender7TriggerDraft.Target],
        count: Int
    ) {
        guard !targets.isEmpty, targets.count == count else {
            report.notImported(.triggers, name, reason: .unnamedTriggerItems)
            return
        }
        // Two Bartender names can refer to the same Rebrab item.
        var seen = Set<String>()
        let unique = targets.filter { seen.insert($0.id).inserted }
        addDraft(.init(combination: combination, conditions: conditions, action: .showItems(targets: unique)), name: name)
    }

    private mutating func addDraft(_ draft: Bartender7TriggerDraft, name: Bartender7ImportReport.Subject) {
        guard draft.isWithinLimits else {
            report.notImported(.triggers, name, reason: .triggerShape)
            return
        }
        guard drafts.count < ImportedTriggerDraftLimits.maximumDrafts else {
            report.notImported(.triggers, name, reason: .triggerLimit)
            return
        }
        guard signatures.insert(draft.signature).inserted else {
            report.notImported(.triggers, name, reason: .duplicateTrigger)
            return
        }
        drafts.append(draft)
        let note: LocalizedStringResource = switch draft.conditions {
        case [.onBatteryPower]: Bartender7ImportReason.powerReview
        case [.wifiDisconnected]: Bartender7ImportReason.wifiReview
        default: Bartender7ImportReason.triggerReview
        }
        report.imported(.triggers, name, note: note)
    }
}
