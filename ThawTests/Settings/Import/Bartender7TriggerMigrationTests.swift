//
//  Bartender7TriggerMigrationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw
import ThawModuleKit

@MainActor
@Suite("Bartender 7 trigger migration")
struct Bartender7TriggerMigrationTests {
    private let app = ["appRunning": ["bundleIdentifier": "com.example.editor"]]
    private let items = ["showItems": ["stableKeys": ["module:Battery"]]]

    private func battery(_ percent: Any, comparison: Any = "below") -> [String: Any] {
        ["batteryLevel": ["percentage": percent, "comparison": comparison]]
    }

    private func read(
        _ conditions: [Any], combination: Any = "all", action: Any? = nil, version: Any? = 1
    ) -> Bartender7TriggerReader {
        let trigger: [String: Any] = [
            "name": "Rule", "isEnabled": true, "conditions": conditions.map { ["configuration": $0] },
            "action": action ?? items, "combination": combination,
        ]
        var document: [String: Any] = ["triggers": [trigger]]
        document["schemaVersion"] = version
        var reader = Bartender7TriggerReader(knownBundleIDs: [], appName: { _ in "Editor" })
        reader.read(domain: ["GoldenGateTriggerDocument": document])
        return reader
    }

    @Test("The profile switch points at its imported entry, never the source ID")
    func profileSwitch() throws {
        var domain = Bartender7Fixtures.presetDomain()
        domain["GoldenGateTriggerDocument"] = Bartender7Fixtures.json(Bartender7Fixtures.triggerDocument)
        let result = try Bartender7Fixtures.makeImport(domain: domain)
        let profile = try #require(result.bundle.entries.last?.profile)
        let draft = try #require(result.triggers.last)
        #expect(draft.action == .switchProfile(profileID: profile.id, name: "Work", restorePrevious: true))
        #expect(profile.id.uuidString != domain["GoldenGateSelectedProfileID"] as? String)
        #expect(result.report.outcome(for: "Switch at work")?.isImported == true)
        #expect(!draft.isEnabled)
        let imported = result.appImport(as: .bartender7)
        let repeatedID = UUID()
        for ids in [[], [UUID()], [repeatedID, repeatedID]] {
            #expect(imported.resolvedDrafts(profileIDs: ids, added: 2).count == 3)
        }
        #expect(imported.resolvedDrafts(profileIDs: [UUID(), UUID()], added: 1).count == 3)
    }

    @Test("A missing, ambiguous or unimported preset never turns into a switch")
    func missingProfile() throws {
        let id = "B0000000-0000-0000-0000-000000000002"
        for ids in [[], ["Work"], [id, id], [id, id.lowercased()]] {
            var domain = Bartender7Fixtures.presetDomain()
            domain["GoldenGateProfiles"] = ids.map { ["id": $0, "name": "Work"] }
            domain["GoldenGateTriggerDocument"] = Bartender7Fixtures.json(Bartender7Fixtures.triggerDocument)
            let result = try Bartender7Fixtures.makeImport(domain: domain)
            #expect(result.report.outcome(for: "Switch at work") == .notImported(reason: .triggerProfile))
            #expect(result.triggers.count == 3)
        }
    }

    @Test("Only explicit restoration policies carry over on a preset switch")
    func restoration() throws {
        var domain = Bartender7Fixtures.presetDomain()
        for policy in ["keepApplied", "unknown", ""] {
            domain["GoldenGateTriggerDocument"] = Bartender7Fixtures.triggerDocument.replacingOccurrences(of: "restorePrevious", with: policy)
            let result = try Bartender7Fixtures.makeImport(domain: domain)
            if policy == "keepApplied" {
                let profile = try #require(result.bundle.entries.last?.profile)
                #expect(result.triggers.last?.action == .switchProfile(profileID: profile.id, name: "Work", restorePrevious: false))
            } else {
                #expect(result.report.outcome(for: "Switch at work")?.isImported == false)
            }
        }
    }

    @Test("All and any keep every condition together in one disabled draft")
    func combinedRules() throws {
        for combine in ["all", "any"] {
            let reader = read([app, battery(1), battery(99, comparison: ["above": [String: String]()])], combination: combine)
            let draft = try #require(reader.drafts.first)
            #expect(reader.drafts.count == 1)
            #expect(draft.combination.rawValue == combine)
            #expect(draft.conditions == [
                .appRunning(bundleID: "com.example.editor", name: "Editor"),
                .batteryLevel(comparison: .below, percent: 1),
                .batteryLevel(comparison: .above, percent: 99),
            ])
            #expect(!draft.isEnabled)
        }
    }

    @Test("Unsupported or malformed conditions refuse the entire rule")
    func malformedConditions() {
        for value: Any in [0, -1, 100, 25.5, false, true, "15", NSNull(), Double.infinity] {
            #expect(read([app, battery(value)], combination: "any").drafts.isEmpty)
        }
        for comparison: Any in ["atMost", false, ["above": 5], ["below": ["negated": true]], ["below": [:], "above": [:]]] {
            #expect(read([battery(20, comparison: comparison)]).drafts.isEmpty)
        }
        for combination: Any in ["none", 1, ["all": true], ["any": ["negated": true]]] {
            #expect(read([app], combination: combination).drafts.isEmpty)
        }
        let unknown = ["script": ["body": "never import this field"]]
        let reader = read([app, unknown], combination: "any")
        #expect(reader.drafts.isEmpty)
        #expect(reader.report.outcome(for: "Rule") == .notImported(reason: .triggerKind))
        #expect(read([]).drafts.isEmpty)
        #expect(read([app], action: unknown).drafts.isEmpty)
        #expect(read([app], action: ["showItems": ["stableKeys": ["module:Battery", 3] as [Any]]]).drafts.isEmpty)
    }

    @Test("Unnameable items are reported without keeping a partial action")
    func incompleteAction() {
        let reader = read([app], action: ["showItems": ["stableKeys": ["module:Battery", "slot:com.example.App:1"]]])
        #expect(reader.drafts.isEmpty)
        #expect(reader.report.outcome(for: "Rule") == .notImported(reason: .unnamedTriggerItems))
    }

    @Test("Unknown, absent and mistyped schema versions are reported")
    func schema() {
        for version: Any? in [nil, true, "1", 0, 2, 1.1] {
            let reader = read([app], version: version)
            #expect(reader.drafts.isEmpty)
            #expect(reader.report.outcome(for: "GoldenGateTriggerDocument") == .notImported(reason: .unreadable))
        }
    }

    @Test("Lists above the limits are not truncated into valid conditions or actions")
    func oversized() {
        let conditions = Array(repeating: app, count: ImportedTriggerDraftLimits.maximumConditions + 1)
        #expect(read(conditions).drafts.isEmpty)
        let keys = Array(repeating: "module:Battery", count: ImportedTriggerDraftLimits.maximumItems + 1)
        #expect(read([app], action: ["showItems": ["stableKeys": keys]]).drafts.isEmpty)
        var reader = Bartender7TriggerReader(knownBundleIDs: [], appName: { $0 })
        let document: [String: Any] = [
            "schemaVersion": 1, "triggers": Array(repeating: 42, count: Bartender7TriggerReader.maxTriggers + 1),
        ]
        reader.read(domain: ["GoldenGateTriggerDocument": document])
        #expect(reader.drafts.isEmpty)
        #expect(reader.report.entries.count == Bartender7TriggerReader.maxTriggers + 1)
    }
}
