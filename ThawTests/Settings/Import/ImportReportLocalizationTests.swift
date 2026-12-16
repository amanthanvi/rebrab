//
//  ImportReportLocalizationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

@MainActor
@Suite("Import report localization")
struct ImportReportLocalizationTests {
    @Test("Every reason the preview can show or speak has a key in the app catalog")
    func everyReasonHasACatalogKey() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appending(path: "Thaw/Resources/Localizable.xcstrings"))
        let catalog = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(catalog["strings"] as? [String: Any])
        for reason in Bartender7ImportReason.allCases {
            let detail = try #require(Bartender7ImportReport.Outcome.notImported(reason: reason).detail)
            #expect(detail.key == reason.localized.key)
            let present = strings[detail.key] != nil
            #expect(present, "Missing reason for \(reason): \(detail.key)")
        }
        #expect(strings[Bartender7ImportReason.triggerReview.key] != nil)
        #expect(strings[Bartender7ImportReason.powerReview.key] != nil)
        #expect(strings[Bartender7ImportReason.wifiReview.key] != nil)

        let saneBar = try SaneBarImporter.makeImport(exportFile: ImportFixtures.saneBarExport())
        let tint = try #require(saneBar.report.outcome(for: "menu bar tint, border and shadow")?.detail)
        #expect(tint.key == "solid color")
        #expect(strings[tint.key] != nil)
    }

    @Test("Known settings and the Bar fallback give the reason for their own source")
    func settingReasons() throws {
        var domain = ImportFixtures.bartender6Domain()
        domain["BartenderBarFutureOption"] = true
        let bartender = try Bartender6Importer.makeImport(domain: domain, environment: ImportFixtures.environment)
        #expect(bartender.report.outcome(for: "MouseExitDelay") == .notImported(reason: .mouseExitDelay))
        #expect(bartender.report.outcome(for: "BartenderBarFutureOption") == .notImported(reason: .barAppearance))

        let ice = try IceImporter.makeImport(domain: ImportFixtures.iceDomain())
        let saneBar = try SaneBarImporter.makeImport(exportFile: ImportFixtures.saneBarExport())
        #expect(ice.report.outcome(for: "ItemSpacingOffset") == .notImported(reason: .spacingRelaunchesApps))
        #expect(saneBar.report.outcome(for: "menuBarSpacing") == .notImported(reason: .spacingRelaunchesApps))
        #expect(saneBar.report.outcome(for: "layoutSnapshot") == .notImported(reason: .saneBarSnapshot))
        #expect(saneBar.report.outcome(for: "com.example.quiet::axid:Pinned")?.detail?.key == "Always Hidden")
    }

    @Test("The preview explains launch at login and the shortcut for a missing preset without exporting the report")
    func previewAndExport() throws {
        var domain = Bartender7Fixtures.presetDomain()
        let shortcut = "KeyboardShortcuts_golden-gate-profile-B0000000-0000-0000-0000-000000000009"
        domain[shortcut] = domain["KeyboardShortcuts_golden-gate-profile-B0000000-0000-0000-0000-000000000002"]
        domain["launchAtLogin.isEnabled"] = true
        var result = try Bartender7Fixtures.makeImport(domain: domain).appImport(as: .bartender7)
        let lines = MenuBarAppImportPreview(result).groups.flatMap(\.notImported)
        let login = try #require(lines.first { $0.subject == "launchAtLogin.isEnabled" })
        let missing = try #require(lines.first { $0.subject == shortcut })
        #expect(login.outcome.detail?.key == "Rebrab keeps this outside profiles; set it in Settings after importing")
        #expect(missing.outcome.detail?.key == "The preset this shortcut applies wasn't imported, so no profile carries it")
        let data = try result.exportData()
        result.report = Bartender7ImportReport()
        #expect(try result.exportData() == data)
    }

    @Test("Layout and shortcut notes use Rebrab's localized names while the profile keeps the original keys")
    func sectionAndActionNotes() throws {
        var domain = Bartender7Fixtures.simpleLayoutDomain()
        domain["KeyboardShortcuts_showHiddenItems"] = ["carbonKeyCode": 49, "carbonModifiers": 0x100]
        let result = try Bartender7Fixtures.makeImport(domain: domain)
        #expect(result.report.outcome(for: "com.example.monitor-MeterA")?.detail?.key == "Hidden")
        #expect(result.report.outcome(for: "KeyboardShortcuts_showHiddenItems")?.detail?.key == "Show or hide hidden items")
        let profile = try #require(result.bundle.entries.first?.profile)
        #expect(profile.menuBarLayout.itemOrder?["hidden"]?.isEmpty == false)
        #expect(profile.hotkeys["ToggleHiddenSection"] != nil)
    }
}
