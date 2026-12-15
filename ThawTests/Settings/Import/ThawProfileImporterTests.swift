//
//  ThawProfileImporterTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw
import ThawModuleKit
import ThawUI

/// Thaw's saved profiles and its profile exports arrive as they are, with what changes on import said plainly.
@MainActor
@Suite("Thaw import", .serialized, .windowsOffDesktop)
struct ThawProfileImporterTests {
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static func content(visible: [String] = [], hidden: [String] = []) -> ProfileContent {
        var content = Bartender7ProfileTemplate.defaultBase
        content.generalSettings.showOnHover = true
        let order = ["visible": visible, "hidden": hidden].filter { !$0.value.isEmpty }
        content.menuBarLayout.itemOrder = order
        content.menuBarLayout.savedSectionOrder = order
        return content
    }

    private static func export(_ entries: [ProfileExportEntry], version: Int = 1) throws -> Data {
        var bundle = ProfileExportBundle(entries: entries)
        bundle.version = version
        return try encoder.encode(bundle)
    }

    private static func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "ThawImportTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    @Test("An export file imports as the profiles it holds, unchanged")
    func exportFile() throws {
        let profile = Profile(name: "Travel", content: Self.content(visible: ["com.example.visible:Item"], hidden: ["com.example.hidden:Item"]))
        var entry = ProfileExportEntry(profile: profile)
        entry.associatedDisplayUUID = "SYNTHETIC-DISPLAY"
        let result = try ThawProfileImporter.makeImport(exportFile: Self.export([entry]))
        let imported = try #require(result.bundle.entries.first)
        #expect(result.source == .thaw)
        #expect(imported.profile.name == "Travel")
        #expect(imported.profile.generalSettings.showOnHover)
        #expect(imported.profile.menuBarLayout.itemOrder?["hidden"] == ["com.example.hidden:Item"])
        #expect(imported.associatedDisplayUUID == "SYNTHETIC-DISPLAY")
        #expect(result.report.outcome(for: "Travel")?.isImported == true)
        #expect(result.report.outcome(for: "Travel: 2 item(s) in order")?.isImported == true)
        #expect(result.report.outcome(for: "Travel: automatic display")?.isImported == true)
        if case let .imported(note)? = result.report.outcome(for: "Travel: automatic display") {
            #expect(note?.key.contains("from any profile that has it now") == true)
        }
    }

    /// #526: an apply shortcut Rebrab already uses could never apply the profile (HK-017), so it doesn't come in, nor
    /// does one it can't read; the report says which.
    @Test("An apply shortcut Rebrab already uses or can't read is reported not imported, and its profile comes in without it")
    func takenApplyShortcut() throws {
        let held = KeyCombination(key: .a, modifiers: [.command, .option])
        let free = ProfileExportEntry(
            profile: Profile(name: "Free", content: Self.content()),
            applyShortcut: try JSONEncoder().encode(KeyCombination(key: KeyCode(rawValue: 0x6A), modifiers: [.command, .option]))
        )
        let taken = ProfileExportEntry(profile: Profile(name: "Taken", content: Self.content()), applyShortcut: try JSONEncoder().encode(held))
        let null = ProfileExportEntry(profile: Profile(name: "Null", content: Self.content()), applyShortcut: Data("null".utf8))
        let garbled = ProfileExportEntry(profile: Profile(name: "Garbled", content: Self.content()), applyShortcut: Data([1]))
        let saved = [HotkeyOwner(kind: .item, id: "com.example.app:Item"): held]
        let result = try ThawProfileImporter.makeImport(exportFile: Self.export([free, taken, null, garbled]), savedShortcuts: saved)
        #expect(result.report.outcome(for: "Free: apply shortcut")?.isImported == true)
        #expect(result.report.outcome(for: "Taken: apply shortcut") == .notImported(reason: Bartender7ImportReason.shortcutTaken))
        #expect(result.report.outcome(for: "Taken: shortcuts") == nil, "it had no other shortcut")
        for name in ["Null", "Garbled"] {
            #expect(result.report.outcome(for: "\(name): apply shortcut") == .notImported(reason: Bartender7ImportReason.shortcutUnreadable))
        }
        #expect(result.bundle.entries.map { $0.applyShortcut != nil } == [true, false, false, false])
    }

    @Test("First-run review omits active bindings in both the profile bytes and the report")
    func reviewBeforeApplying() throws {
        let shortcut = try JSONEncoder().encode(KeyCombination(key: KeyCode(rawValue: 0x6A), modifiers: [.command, .option]))
        var entry = ProfileExportEntry(profile: Profile(name: "Desk", content: Self.content()), applyShortcut: shortcut)
        entry.associatedDisplayUUID = "example"
        entry.associatedDisplayName = "Monitor"
        entry.associatedSpaceKey = "A"
        entry.associatedSpaceName = "Desktop"
        var candidate = try ThawProfileImporter.makeImport(exportFile: Self.export([entry]))
        #expect(candidate.report.importedCount == 4)
        candidate.leaveAutomaticSwitchingForReview()
        let saved = try #require(candidate.bundle.entries.first)
        #expect(saved.associatedDisplayUUID == nil && saved.associatedDisplayName == nil)
        #expect(saved.associatedSpaceKey == nil && saved.associatedSpaceName == nil)
        #expect(saved.applyShortcut == nil)
        #expect(candidate.report.outcome(for: "Desk")?.isImported == true)
        #expect(candidate.report.outcome(for: "Desk: automatic display") == .notImported(reason: .setAfterSetup))
        #expect(candidate.report.outcome(for: "Desk: automatic Space") == .notImported(reason: .setAfterSetup))
        #expect(candidate.report.outcome(for: "Desk: apply shortcut") == .notImported(reason: .shortcutAfterSetup))
    }

    @Test("Scripts are reported as coming in switched off")
    func scriptsAreOff() throws {
        var content = Self.content()
        content.automation = ProfileAutomation(preHook: HookScript(path: "/synthetic/script.sh"))
        let result = try ThawProfileImporter.makeImport(exportFile: Self.export([ProfileExportEntry(profile: Profile(name: "Scripted", content: content))]))
        #expect(result.report.outcome(for: "Scripted: scripts") == .imported(note: "Switched off until you approve them"))
    }

    @Test("A file in a newer format, another app's file and a damaged one are refused")
    func refusals() throws {
        #expect(throws: MenuBarAppImportError.unsupportedVersion(.thaw, 2)) {
            try ThawProfileImporter.makeImport(exportFile: Self.export([ProfileExportEntry(profile: Profile(name: "A", content: Self.content()))], version: 2))
        }
        #expect(throws: MenuBarAppImportError.notThisApp(.thaw)) {
            try ThawProfileImporter.makeImport(exportFile: ImportFixtures.saneBarExport())
        }
        #expect(throws: MenuBarAppImportError.notThisApp(.thaw)) {
            try ThawProfileImporter.makeImport(exportFile: Data("nope".utf8))
        }
        #expect(throws: MenuBarAppImportError.nothingToImport(.thaw)) {
            try ThawProfileImporter.makeImport(exportFile: Self.export([]))
        }
    }

    @Test("Thaw's profiles folder imports its saved profiles with the links its manifest keeps")
    func profilesFolder() throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let profile = Profile(name: "Desk", content: Self.content(visible: ["com.example.visible:Item"]))
        var meta = profile.metadata
        meta.associatedDisplayUUID = "SYNTHETIC-DISPLAY"
        meta.keepsLayoutChangesSetting = false
        try Self.encoder.encode(profile).write(to: directory.appending(path: "\(profile.id.uuidString).json"))
        try Self.encoder.encode([meta]).write(to: directory.appending(path: "profiles.json"))

        #expect(ThawSource.savedProfileCount(in: directory) == 1)
        let result = try ThawSource.makeImport(directory: directory)
        let entry = try #require(result.bundle.entries.first)
        #expect(entry.profile.name == "Desk")
        #expect(entry.associatedDisplayUUID == "SYNTHETIC-DISPLAY")
        #expect(entry.keepsLayoutChanges == false)
    }

    @Test("A saved profile that can't be read is named, and the others still import")
    func unreadableProfile() throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let good = Profile(name: "Good", content: Self.content())
        let broken = Profile(name: "Broken", content: Self.content())
        try Self.encoder.encode(good).write(to: directory.appending(path: "\(good.id.uuidString).json"))
        try Data("{".utf8).write(to: directory.appending(path: "\(broken.id.uuidString).json"))
        try Self.encoder.encode([good.metadata, broken.metadata]).write(to: directory.appending(path: "profiles.json"))

        let result = try ThawSource.makeImport(directory: directory)
        #expect(result.bundle.entries.map(\.profile.name) == ["Good"])
        #expect(result.report.outcome(for: "Broken") == .notImported(reason: Bartender7ImportReason.unreadable))
    }

    @Test("A folder with no manifest has nothing to import")
    func emptyFolder() throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(ThawSource.savedProfileCount(in: directory) == 0)
        #expect(throws: MenuBarAppImportError.nothingToImport(.thaw)) { try ThawSource.makeImport(directory: directory) }
    }

    @Test("A file read follows no link and refuses a directory")
    func fileReading() throws {
        let directory = try Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let target = directory.appending(path: "target.json")
        try Data("{}".utf8).write(to: target)
        let link = directory.appending(path: "link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(try MenuBarAppImportFiles.read(target) == Data("{}".utf8))
        #expect(throws: MenuBarAppImportError.unreadable) { try MenuBarAppImportFiles.read(link) }
        #expect(throws: MenuBarAppImportError.unreadable) { try MenuBarAppImportFiles.read(directory) }
    }
}
