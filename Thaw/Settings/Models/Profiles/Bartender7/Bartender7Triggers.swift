//
//  Bartender7Triggers.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

/// A Rebrab trigger made from a Bartender trigger: while an app runs, show
/// some items. Its fields and their names match the Triggers module's stored
/// trigger, so a draft encodes straight into that module's store.
nonisolated struct Bartender7TriggerDraft: Codable, Equatable {
    nonisolated struct Target: Codable, Equatable {
        var id: String
        var name: String
    }

    var id = UUID()
    var appBundleID: String
    var appName: String
    var targets: [Target]
    /// Always false: imported triggers stay off until the person reviews them.
    var isEnabled = false

    /// Whether the Triggers module will take it in: the shared contract in ThawModuleKit.
    var isWithinLimits: Bool {
        ImportedTriggerDraftLimits.isWellFormed(appBundleID: appBundleID, appName: appName, items: targets.map { ($0.id, $0.name) })
    }
}

/// Reads both of Bartender 7.2.1's trigger stores.
///
/// TriggerSettings holds the Bartender 5 and 6 style triggers, keyed by an
/// identifier, each with a type list, a type-specific dictionary and the items
/// to show. GoldenGateTriggerDocument holds the macOS 27 triggers as JSON with
/// a schema version; each trigger has conditions, a way of combining them, and
/// one action (show items, show an app, or switch to a preset).
nonisolated struct Bartender7TriggerReader {
    private(set) var drafts: [Bartender7TriggerDraft] = []
    private(set) var report = Bartender7ImportReport()

    let knownBundleIDs: Set<String>
    let appName: (String) -> String

    /// The most triggers read from each store.
    static let maxTriggers = 200

    init(knownBundleIDs: Set<String>, appName: @escaping (String) -> String) {
        self.knownBundleIDs = knownBundleIDs
        self.appName = appName
    }

    mutating func read(domain: [String: Any]) {
        if let legacy = Bartender7Values.dictionary(domain["TriggerSettings"]) {
            for key in legacy.keys.sorted().prefix(Self.maxTriggers) {
                readLegacy(Bartender7Values.dictionary(legacy[key]) ?? [:], key: key)
            }
        }
        if let value = domain["GoldenGateTriggerDocument"] {
            readDocument(value)
        }
    }

    // MARK: Bartender 5 and 6 style

    private mutating func readLegacy(_ trigger: [String: Any], key: String) {
        let name = Bartender7Values.string(trigger["name"]) ?? key
        let types = Bartender7Values.strings(trigger["type"])
        if Bartender7Values.string(trigger["profileToActivate"]) != nil {
            report.notImported(.triggers, name, reason: .triggerProfile)
            return
        }
        let items = Bartender7Values.dictionary(trigger["menuBarItemsToActivate"]) ?? [:]
        let specific = Bartender7Values.dictionary(trigger["triggerSpecificDict"]) ?? [:]
        // This import converts only a trigger whose one condition is an app running. One that also checks
        // the battery, or watches for the app being frontmost or quitting, is left to set up in Triggers.
        guard types == [Self.legacyAppType], Self.legacyWatchesRunning(specific),
              let bundleID = legacyAppBundleID(specific)
        else {
            report.notImported(.triggers, "\(name) (\(types.joined(separator: ", ")))", reason: .triggerKind)
            return
        }
        let targets = items.keys.sorted().compactMap { target(key: $0, name: Bartender7Values.string(items[$0])) }
        addDraft(name: name, bundleID: bundleID, targets: targets)
    }

    /// The older stores' type name for an app trigger, by analogy with the
    /// Battery, WiFi and Script names a real 7.2.1 file holds.
    static let legacyAppType = "App"

    /// The "when" choices that mean the app is running. Any other choice
    /// (focused, quit, or one this importer doesn't know) is refused.
    static let legacyRunningChoices: Set<String> = ["Running", "IsRunning", "Launched", "Open"]

    /// True only when the trigger says when it fires and every such choice means running;
    /// a trigger that doesn't say could be watching for anything.
    private static func legacyWatchesRunning(_ specific: [String: Any]) -> Bool {
        let whenKeys = specific.keys.filter { $0.localizedCaseInsensitiveContains("when") }
        return !whenKeys.isEmpty && whenKeys.allSatisfy { key in
            Bartender7Values.string(specific[key]).map(legacyRunningChoices.contains) ?? false
        }
    }

    /// Bartender's app triggers name the app under a key mentioning the app or
    /// bundle; only a well-formed bundle identifier counts.
    private func legacyAppBundleID(_ specific: [String: Any]) -> String? {
        specific.keys.sorted().lazy
            .filter { $0.localizedCaseInsensitiveContains("app") || $0.localizedCaseInsensitiveContains("bundle") }
            .compactMap { Bartender7Values.string(specific[$0]) }
            .first(where: Bartender7Values.isBundleID)
    }

    // MARK: macOS 27 style

    private mutating func readDocument(_ value: Any) {
        guard let document = Bartender7Values.dictionary(value),
              let triggers = Bartender7Values.array(document["triggers"])
        else {
            report.notImported(.triggers, "GoldenGateTriggerDocument", reason: .unreadable)
            return
        }
        for case let trigger as [String: Any] in triggers.prefix(Self.maxTriggers) {
            readTrigger(trigger)
        }
    }

    private mutating func readTrigger(_ trigger: [String: Any]) {
        let name = Bartender7Values.string(trigger["name"]) ?? "Trigger"
        let action = Self.taggedCase(trigger["action"])
        let rawConditions = Bartender7Values.array(trigger["conditions"]) ?? []
        let conditions = rawConditions.compactMap {
            Self.taggedCase(Bartender7Values.dictionary($0)?["configuration"])
        }
        guard let action, action.tag == "showItems" else {
            let reason = action?.tag == "activateProfile" ? Bartender7ImportReason.triggerProfile : Bartender7ImportReason.triggerKind
            report.notImported(.triggers, name, reason: reason)
            return
        }
        let combination = Self.taggedCase(trigger["combination"])?.tag ?? Bartender7Values.string(trigger["combination"]) ?? "all"
        let apps = conditions.filter { $0.tag == "appRunning" }
            .compactMap { Bartender7Values.string($0.fields["bundleIdentifier"]) }
            .filter(Bartender7Values.isBundleID)
        // This import writes one app per trigger draft, so any-of becomes one draft per app, and all-of only one condition.
        // A condition that doesn't parse counts against the trigger, so nothing is dropped unseen.
        guard !apps.isEmpty, apps.count == rawConditions.count, apps.count == 1 || combination == "any" else {
            report.notImported(.triggers, name, reason: .triggerKind)
            return
        }
        let targets = Bartender7Values.strings(action.fields["stableKeys"]).compactMap { target(key: $0, name: nil) }
        for bundleID in apps {
            addDraft(name: name, bundleID: bundleID, targets: targets)
        }
    }

    /// Swift's coding of an enum case with values: one key naming the case,
    /// holding the values by label. A bare string is a case without values.
    static func taggedCase(_ value: Any?) -> (tag: String, fields: [String: Any])? {
        if let tag = Bartender7Values.string(value) {
            return (tag, [:])
        }
        guard let dictionary = Bartender7Values.dictionary(value), dictionary.count == 1,
              let only = dictionary.first
        else { return nil }
        return (only.key, Bartender7Values.dictionary(only.value) ?? [:])
    }

    // MARK: Drafts

    private func target(key: String, name: String?) -> Bartender7TriggerDraft.Target? {
        let parsed = Bartender7ItemKey.parse(key, knownBundleIDs: knownBundleIDs)
        guard let identifier = parsed.rebrabIdentifier, case let .item(_, title) = parsed else { return nil }
        return Bartender7TriggerDraft.Target(id: identifier, name: name ?? title)
    }

    private mutating func addDraft(name: String, bundleID: String, targets: [Bartender7TriggerDraft.Target]) {
        var seen = Set<String>()
        // Two Bartender names for one item would make the Rebrab trigger invalid.
        let targets = targets.filter { seen.insert($0.id).inserted }
        guard !targets.isEmpty else {
            report.notImported(.triggers, name, reason: .unnamedTriggerItems)
            return
        }
        // One contract with the Triggers module, which takes in only drafts that pass it: whatever is imported here arrives.
        let draft = Bartender7TriggerDraft(appBundleID: bundleID, appName: appName(bundleID), targets: targets)
        guard draft.isWithinLimits else {
            report.notImported(.triggers, name, reason: .triggerShape)
            return
        }
        guard drafts.count < ImportedTriggerDraftLimits.maximumDrafts else {
            report.notImported(.triggers, name, reason: .triggerLimit)
            return
        }
        drafts.append(draft)
        report.imported(.triggers, name, note: Bartender7ImportReason.triggerReview)
    }
}
