//
//  ImportedTriggerMigrationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
import ThawModuleKit
@testable import TriggersCore

@Suite("Extended imported trigger drafts")
struct ImportedTriggerMigrationTests {
    private typealias Draft = ImportedTriggerDraft
    private let app = Draft.Condition.appRunning(bundleID: "com.example.app", name: " Editor ")
    private let low = Draft.Condition.batteryLevel(comparison: .below, percent: 20)
    private let items = Draft.Action.showItems(targets: [.init(id: "com.example.h:One", name: " One ")])

    private func read(_ drafts: [Draft], existing: [Trigger] = []) throws -> [Trigger] {
        let data = try JSONEncoder().encode(ImportedTriggerDraftBatch(rules: drafts))
        return ImportedTriggerDrafts.triggers(from: data, adding: existing).added
    }

    @Test("A battery rule switches to the saved profile, stays off and keeps its restoration choice", arguments: [true, false])
    func profileRestore(_ restore: Bool) throws {
        let id = UUID()
        var draft = Draft(conditions: [low], action: .switchProfile(profileID: id, name: " Work ", restorePrevious: restore))
        draft.isEnabled = true
        let trigger = try #require(try read([draft]).first)
        #expect(!trigger.isEnabled && trigger.isValid)
        #expect(trigger.condition == .batteryLevel(.init(threshold: .below, percent: 20)))
        #expect(trigger.actions == [.switchProfile(profileID: id, name: "Work", restorePrevious: restore)])
        #expect(trigger.id == draft.id)
    }

    @Test("Flat app and battery tests stay together in one rule")
    func mixed() throws {
        let high = Draft.Condition.batteryLevel(comparison: .above, percent: 20)
        let expected: [Condition] = [.appRunning(.init(bundleID: "com.example.app", name: "Editor")), .batteryLevel(.init(threshold: .above, percent: 20))]
        for combine in [Draft.Combination.all, .any] {
            let draft = Draft(combination: combine, conditions: [app, high], action: items)
            let added = try read([draft])
            let trigger = try #require(added.first)
            #expect(added.count == 1 && !trigger.isEnabled)
            #expect(trigger.condition == (combine == .all ? .all(expected) : .any(expected)))
            #expect(trigger.actions == [.showItems([.init(id: "com.example.h:One", name: "One")])])
        }
    }

    @Test("Power source and disconnected Wi-Fi drafts stay off and need no network name")
    func powerAndDisconnection() throws {
        var power = Draft(conditions: [.onBatteryPower], action: items)
        var wifi = Draft(conditions: [.wifiDisconnected], action: items)
        power.isEnabled = true
        wifi.isEnabled = true
        let rules = try read([power, wifi])
        try #require(rules.count == 2)
        #expect(rules.allSatisfy { !$0.isEnabled && $0.condition.requiredPermissions.isEmpty })
        let unplugged = rules[0].condition
        let disconnected = rules[1].condition
        var environment = TriggerEnvironment()
        #expect(unplugged.evaluate(in: environment) == .unknown)
        #expect(disconnected.evaluate(in: environment) == .unknown)
        environment.battery = .present(level: 99, source: .battery, isCharging: false)
        environment.wifi = .notConnected
        #expect(unplugged.evaluate(in: environment) == .yes)
        #expect(disconnected.evaluate(in: environment) == .yes)
        environment.battery = .present(level: 12, source: .adapter, isCharging: false)
        environment.wifi = .connected(ssid: nil)
        #expect(unplugged.evaluate(in: environment) == .no)
        #expect(disconnected.evaluate(in: environment) == .no)
        environment.wifi = .off
        #expect(disconnected.evaluate(in: environment) == .no)
    }

    @Test("Equal power and Wi-Fi drafts coalesce across imports without hiding other conditions")
    func powerAndWiFiDuplicates() throws {
        let drafts: [Draft] = [.onBatteryPower, .wifiDisconnected, low].map { Draft(conditions: [$0], action: items) }
        let existing = try read(drafts)
        try #require(existing.count == 3)
        let repeated = drafts.map { Draft(conditions: $0.conditions, action: $0.action) }
        #expect(try read(repeated, existing: existing).isEmpty)
        var different = existing
        different[0].condition = .power(.init(kind: .onPower))
        different[1].condition = .wifi(.init(kind: .connectedTo, networks: ["Example"]))
        #expect(try read(repeated, existing: different).count == 2)
    }

    @Test("Only identical rule semantics or an identical ID suppress another import")
    func duplicates() throws {
        let id = UUID()
        let action = Draft.Action.switchProfile(profileID: id, name: "Work", restorePrevious: true)
        let original = Draft(conditions: [app, low], action: action)
        let reordered = Draft(conditions: [low, .appRunning(bundleID: "com.example.app", name: "Renamed")], action: action)
        let others: [Draft] = [
            Draft(combination: .any, conditions: [app, low], action: action),
            Draft(conditions: [app, .batteryLevel(comparison: .above, percent: 20)], action: action),
            Draft(conditions: [app, .batteryLevel(comparison: .below, percent: 21)], action: action),
            Draft(conditions: [app, low], action: .switchProfile(profileID: id, name: "Work", restorePrevious: false)),
            Draft(conditions: [app, low], action: .switchProfile(profileID: UUID(), name: "Work", restorePrevious: true)),
            Draft(conditions: [app, low], action: items),
        ]
        let first = try read([original, reordered] + others)
        #expect(first.count == 1 + others.count)
        #expect(try read([reordered], existing: first).isEmpty)
        let changed = Draft(id: original.id, conditions: [low], action: items)
        #expect(try read([changed], existing: first).isEmpty)
        let unrelated = Trigger(condition: .all([.appRunning(.init(bundleID: "com.example.app", name: "Editor")), .power(.init())]), actions: first.first?.actions ?? [])
        #expect(try read([original], existing: [unrelated]).count == 1)
    }

    @Test("An existing rule with a different delay, duration or cooldown is a separate automation")
    func differentTiming() throws {
        let rule = Draft(conditions: [low], action: items)
        var existing = try #require(try read([Draft(conditions: [low], action: items)]).first)
        #expect(try read([rule], existing: [existing]).isEmpty)
        existing.delaySeconds = 4
        #expect(try read([rule], existing: [existing]).count == 1)
        existing.delaySeconds = 0
        existing.revealDuration = .forever
        #expect(try read([rule], existing: [existing]).count == 1)
        existing.revealDuration = .untilClears
        existing.cooldownSeconds = 60
        #expect(try read([rule], existing: [existing]).count == 1)
    }

    @Test("Unsupported and malformed version 2 drafts leave valid neighbors intact")
    func malformed() throws {
        let good = Draft(conditions: [low], action: items)
        let invalid: [Draft] = [
            Draft(conditions: [], action: items),
            Draft(conditions: [app, .batteryLevel(comparison: .below, percent: 0)], action: items),
            Draft(conditions: [.batteryLevel(comparison: .above, percent: 100)], action: items),
            Draft(conditions: [.appRunning(bundleID: "bad id", name: "App")], action: items),
            Draft(conditions: Array(repeating: app, count: 51), action: items),
            Draft(conditions: [low], action: .switchProfile(profileID: UUID(), name: " ", restorePrevious: true)),
            Draft(conditions: [low], action: .switchProfile(profileID: UUID(), name: "Bad\u{202E}name", restorePrevious: true)),
            Draft(conditions: [low], action: .showItems(targets: [])),
        ]
        #expect(try read(invalid + [good]).map(\.id) == [good.id])

        let encoded = try JSONEncoder().encode(good)
        let raw = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var rules = [[String: Any]]()
        for (key, value): (String, Any) in [
            ("conditions", [["script": ["body": "not imported"]]]), ("combination", "none"),
            ("action", ["switchProfile": ["profileID": "invalid", "name": "Work", "restorePrevious": true] as [String: Any]]),
            ("action", ["switchProfile": ["profileID": UUID().uuidString, "name": "Work"]]),
            ("action", ["script": [:]]),
            ("conditions", [["batteryLevel": ["comparison": "below", "percent": 20] as [String: Any], "extra": [:]]]),
            ("conditions", [["wifiDisconnected": ["network": "Example"]]]),
            ("conditions", [["onBatteryPower": ["percent": 20]]]),
            ("conditions", [["onBatteryPower": [:], "wifiDisconnected": [:]]]),
            ("conditions", [["batteryLevel": ["comparison": "below", "percent": 20, "negated": true] as [String: Any]]]),
            ("action", ["showItems": ["targets": [["id": "com.example.h:B", "name": "Second"]]], "extra": [:]]),
        ] {
            var rule = raw
            rule["id"] = UUID().uuidString
            rule[key] = value
            rules.append(rule)
        }
        for version in [1, 2, 3] {
            let data = try JSONSerialization.data(withJSONObject: ["version": version, "rules": rules + [raw]] as [String: Any])
            let added = ImportedTriggerDrafts.triggers(from: data, adding: []).added
            #expect(added.map(\.id) == (version == 2 ? [good.id] : []))
        }
    }

    @Test("Charging, external power and frontmost app drafts round-trip separately and stay disabled")
    func extraConditions() throws {
        let conditions: [Draft.Condition] = [
            .charging, .onExternalPower, .onBatteryPower, .appFrontmost(bundleID: "com.example.app", name: "Editor"), app,
        ]
        let existing = try read(conditions.map { Draft(conditions: [$0], action: items) })
        try #require(existing.count == 5)
        #expect(existing.allSatisfy { !$0.isEnabled })
        #expect(existing[0].condition == .power(.init(kind: .charging)))
        #expect(existing[1].condition == .power(.init(kind: .onPower)))
        #expect(existing[3].condition == .appFrontmost(.init(bundleID: "com.example.app", name: "Editor")))
        let repeated = conditions.map { Draft(conditions: [$0], action: items) }
        #expect(try read(repeated, existing: existing).isEmpty)
        let invalid = Draft(conditions: [.appFrontmost(bundleID: "bad id", name: "Editor")], action: items)
        #expect(try read([invalid]).isEmpty)
    }
}
