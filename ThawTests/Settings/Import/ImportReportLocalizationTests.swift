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
    @Test("Every reason the preview can show or speak is the reason's own text")
    func everyReasonIsItsOwnText() throws {
        for reason in Bartender7ImportReason.allCases {
            let detail = try #require(Bartender7ImportReport.Outcome.notImported(reason: reason).detail)
            #expect(detail.key == reason.localized.key)
        }

        let saneBar = try SaneBarImporter.makeImport(exportFile: ImportFixtures.saneBarExport())
        let tint = try #require(saneBar.report.outcome(for: "menu bar tint, border and shadow")?.detail)
        #expect(tint.key == "solid color")
    }

    @Test("Bartender refusals identify the file problem with a localized description")
    func fileRefusals() {
        let version = 42
        let refusals: [(any LocalizedError, LocalizedStringResource)] = [
            (Bartender7ImportError.notBartenderPreferences, "These aren't Bartender 7 settings."),
            (Bartender7Source.SourceError.tooLarge, "The file is too large to be Bartender settings."),
            (Bartender7Source.SourceError.unreadable, "The file isn't Bartender settings Rebrab can read."),
            (Bartender7Source.SourceError.newerConfigurationFormat(version), "This Bartender configuration uses format \(version), which Rebrab can't read yet."),
        ]
        for (error, message) in refusals {
            #expect(error.errorDescription == String(localized: message))
        }
    }

    @Test("Generated captions use catalog templates while source keys and private item labels stay out")
    func generatedCaptions() throws {
        let bartender = try Bartender7Fixtures.makeImport(domain: Bartender7Fixtures.presetDomain())
        let ice = try IceImporter.makeImport(domain: ImportFixtures.iceDomain())
        let saneBar = try SaneBarImporter.makeImport(exportFile: ImportFixtures.saneBarExport())
        let entries = bartender.report.entries + ice.report.entries + saneBar.report.entries
        for id in ["Work: 1 spacer(s)", "Work: new items placement", "com.example.notes item named by its label", "menu bar layout", "menu bar tint, border and shadow"] {
            let entry = try #require(entries.first { $0.subject == id })
            let caption = try #require(entry.title.caption)
            #expect(entry.title.displayName == String(localized: caption))
        }
        let item = try #require(entries.first { $0.subject == "com.example.notes item named by its label" })
        #expect(!item.title.displayName.contains("Notes"))
        let key = try #require(entries.first { $0.subject == "ItemSpacingOffset" })
        #expect(key.title.caption == nil)
        #expect(key.title.displayName == "ItemSpacingOffset")
    }

    @Test("A refused shortcut and a deferred display keep their lookup IDs and interpolate the original profile name")
    func refusedBindingCaptions() throws {
        let name = "Desk %@ **A**"
        var entry = ProfileExportEntry(profile: Profile(name: name, content: Bartender7ProfileTemplate.defaultBase), applyShortcut: Data([1]))
        entry.associatedDisplayUUID = "fixture"
        var result = try ThawProfileImporter.makeImport(entries: [entry], unreadable: [])
        result.leaveAutomaticSwitchingForReview()
        let preview = MenuBarAppImportPreview(result)
        let lines = preview.groups.flatMap(\.notImported)
        let shortcut = try #require(lines.first { $0.subject == "\(name): apply shortcut" })
        let display = try #require(lines.first { $0.subject == "\(name): automatic display" })
        #expect(shortcut.outcome == .notImported(reason: .shortcutUnreadable))
        #expect(display.outcome == .notImported(reason: .setAfterSetup))
        #expect(shortcut.title.caption?.key == "%@: apply shortcut")
        #expect(display.title.caption?.key == "%@: automatic display")
        #expect(shortcut.title.displayName.contains(name))
        #expect(display.title.displayName.contains(name))
        #expect(preview.profiles.first?.name == name)
        #expect(preview.groups.flatMap(\.imported).first?.title.caption == nil)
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
