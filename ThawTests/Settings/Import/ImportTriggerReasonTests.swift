//
//  ImportTriggerReasonTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// Rebrab's triggers watch battery, power, Wi-Fi, schedules, scripts and more, and can switch profiles.
/// What an import leaves out is a limit of the import, so the reasons say that, not that triggers can't.
@MainActor
@Suite("Trigger import reasons")
struct ImportTriggerReasonTests {
    @Test("A Bartender trigger the import leaves out names the import's limit and points to Rebrab's Triggers")
    func bartenderReasons() throws {
        var domain = Bartender7Fixtures.simpleLayoutDomain()
        var rules = Bartender7Fixtures.legacyTriggers()
        rules["unsupported"] = ["name": "On schedule", "type": ["Time"]] as [String: Any]
        domain["TriggerSettings"] = rules
        domain["GoldenGateTriggerDocument"] = Bartender7Fixtures.json(Bartender7Fixtures.triggerDocument)
        let report = try Bartender7Fixtures.makeImport(domain: domain).report
        let notConverted = "Rebrab couldn’t import this combination of conditions and actions. Set it up in Settings › Triggers."
        let switchesPreset = "Rebrab couldn’t match this preset switch to an imported profile and its restore setting. Set it up in Settings › Triggers."
        #expect(Bartender7ImportReason.triggerKind.localized.key == notConverted)
        #expect(Bartender7ImportReason.triggerProfile.localized.key == switchesPreset)
        #expect(report.outcome(for: "On schedule (Time)") == .notImported(reason: .triggerKind))
        #expect(report.outcome(for: "Battery on half charge")?.detail?.key == Bartender7ImportReason.powerReview.key)
        #expect(report.outcome(for: "Wi-Fi gone")?.detail?.key == Bartender7ImportReason.wifiReview.key)
        #expect(report.outcome(for: "Low battery")?.isImported == true)
        #expect(report.outcome(for: "Work preset at nine") == .notImported(reason: .triggerProfile))
        #expect(report.outcome(for: "Switch at work") == .notImported(reason: .triggerProfile))
    }

    @Test("SaneBar's triggers are named as left out by the import")
    func saneBarReason() throws {
        let result = try SaneBarImporter.makeImport(exportFile: ImportFixtures.saneBarExport())
        let reason = "This import doesn't bring in SaneBar's triggers; set them up again in Rebrab's Triggers"
        #expect(Bartender7ImportReason.saneBarTriggers.localized.key == reason)
        #expect(result.report.outcome(for: "showOnAppLaunch") == .notImported(reason: .saneBarTriggers))
        #expect(result.report.outcome(for: "triggerApps") == .notImported(reason: .saneBarTriggers))
    }
}
