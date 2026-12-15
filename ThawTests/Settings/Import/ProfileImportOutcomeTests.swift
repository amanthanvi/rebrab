//
//  ProfileImportOutcomeTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import SwiftUI
import Testing
@testable import Thaw
import ThawUI

@MainActor
@Suite("Profile import write outcomes", .serialized, .scratchDefaults)
struct ProfileImportOutcomeTests {
    private let key = KeyCombination(key: .a, modifiers: [.command, .option, .control])

    private func entry(_ name: String, shortcut: Data? = nil) -> ProfileExportEntry {
        ProfileExportEntry(profile: Profile(name: name, content: Bartender7ProfileTemplate.defaultBase), applyShortcut: shortcut)
    }

    @Test("A plain file reports its count with and without a refused shortcut", arguments: [false, true])
    func plainFileNotice(refused: Bool) throws {
        try ProfileTestDirectory.withManager(seeding: ["Existing"]) { manager, folder in
            let file = folder.appending(path: "incoming.json")
            let shortcut = try JSONEncoder().encode(key)
            let bundle = ProfileExportBundle(entries: [entry("Desk", shortcut: refused ? shortcut : nil), entry("Home")])
            try manager.encoder.encode(bundle).write(to: file)
            let state = ProfileManager.$directoryOverride.withValue(folder) { AppState() }
            Defaults.store.set("unreadable", forKey: Defaults.Key.profileHotkeys.rawValue)
            #expect(!HotkeyConflicts.saved().values.contains(key))
            var message: String?
            let runner = ProfilePageRunner(
                performer: ProfilePagePerformer(profileManager: manager, appState: state),
                remote: nil, undoManager: nil, errorMessage: .constant(nil)
            )
            ProfileSettingsPane.FileChoosers(open: { file }).importProfile(using: runner) { message = $0 }
            #expect(manager.profiles.map(\.name) == ["Existing", "Desk", "Home"])
            #expect(Defaults.store.string(forKey: Defaults.Key.profileHotkeys.rawValue) == "unreadable")
            let notice = try #require(message)
            #expect(notice.contains("2 profiles added"))
            #expect(notice.contains("1 profile shortcut") == refused)
        }
    }

    private func sheet(
        _ entries: [ProfileExportEntry],
        manager: ProfileManager,
        trigger: Bool = false,
        writeDrafts: @escaping @MainActor ([Bartender7TriggerDraft]) -> ImportedTriggerDraftsWriter.WriteResult = { _ in .init() }
    ) throws -> ProfileImportModel {
        let data = try manager.encoder.encode(ProfileExportBundle(entries: entries))
        let state = ProfileManager.$directoryOverride.withValue(manager.manifestURL.deletingLastPathComponent()) { AppState() }
        let runner = ProfilePageRunner(
            performer: ProfilePagePerformer(profileManager: manager, appState: state),
            remote: nil, undoManager: nil, errorMessage: .constant(nil)
        )
        let model = ProfileImportModel(services: .init(
            detect: { _ in .init() },
            readInstalled: { _, _ in
                var result = try ThawProfileImporter.makeImport(exportFile: data, savedShortcuts: HotkeyConflicts.saved())
                if trigger {
                    result.triggerDrafts = [.init(appBundleID: "com.example.app", appName: "App", targets: [.init(id: "com.example:item", name: "Item")])]
                }
                return result
            },
            readFile: { _, _, _ in throw MenuBarAppImportError.unreadable },
            chooseFile: { _ in nil },
            apply: runner.importProfiles,
            writeTriggerDrafts: writeDrafts
        ))
        model.receiveCurrentSetup(Bartender7ProfileTemplate.defaultBase)
        model.chooseInstalled(.thaw)
        return model
    }

    @Test("The sheet resolves a switch only to the new saved profile, even when a name was already taken", arguments: [false, true])
    func switchToImportedProfile(olderReply: Bool) throws {
        try ProfileTestDirectory.withManager(seeding: ["Work"]) { manager, _ in
            var domain = Bartender7Fixtures.presetDomain()
            domain["GoldenGateTriggerDocument"] = Bartender7Fixtures.json(Bartender7Fixtures.triggerDocument)
            domain["KeyboardShortcuts_golden-gate-profile-B0000000-0000-0000-0000-000000000002"] = nil
            let result = try Bartender7Fixtures.makeImport(domain: domain).appImport(as: .bartender7)
            var written = [Bartender7TriggerDraft]()
            let model = ProfileImportModel(services: .init(
                detect: { _ in .init() },
                readInstalled: { _, _ in result },
                readFile: { _, _, _ in throw MenuBarAppImportError.unreadable },
                chooseFile: { _ in nil },
                apply: { data, done in
                    do {
                        let saved = try manager.importProfile(fromContents: data)
                        let reply = olderReply
                            ? Data(#"{"added":2,"skippedShortcuts":0}"#.utf8)
                            : try JSONEncoder().encode(saved)
                        done(.reported(try JSONDecoder().decode(ProfileImportResult.self, from: reply)))
                    } catch {
                        Issue.record(error)
                        done(.notStarted)
                    }
                },
                writeTriggerDrafts: { drafts in
                    written = drafts
                    return .init(kept: drafts.count)
                }
            ))
            model.receiveCurrentSetup(Bartender7ProfileTemplate.defaultBase)
            model.chooseInstalled(.bartender7)
            #expect(written.isEmpty)
            model.apply()
            let newWork = try #require(manager.profiles.last)
            #expect(manager.profiles.map(\.name) == ["Work", "Home", "Work"])
            #expect(newWork.id != result.bundle.entries.last?.profile.id)
            #expect(written.allSatisfy { !$0.isEnabled })
            guard case let .done(added, triggers, note) = model.stage else {
                Issue.record("Expected a completion report")
                return
            }
            #expect(added == 2)
            if olderReply {
                #expect(triggers == 3 && written.count == 3)
                #expect(note?.contains("Triggers that switch profiles were skipped") == true)
            } else {
                #expect(triggers == 4 && written.count == 4)
                #expect(written.last?.action == .switchProfile(profileID: newWork.id, name: "Work", restorePrevious: true))
                #expect(note == nil)
            }
        }
    }

    @Test("A shortcut claimed after preview stays with its owner and the sheet reports both shortcut and trigger warnings")
    func stalePreview() throws {
        try ProfileTestDirectory.withManager(seeding: []) { manager, _ in
            let data = try JSONEncoder().encode(key)
            let model = try sheet([entry("Desk", shortcut: data)], manager: manager, trigger: true) { drafts in
                .init(droppedForLimit: drafts.count, keyIsFull: true)
            }
            guard case let .preview(preview) = model.stage else {
                Issue.record("Expected a preview")
                return
            }
            #expect(preview.groups.contains { $0.area == .hotkeys && !$0.imported.isEmpty })
            let held = [HotkeyAction.toggleHiddenSection.rawValue: data]
            HotkeyBindingStore.actions.setRawBindings(held)
            model.apply()
            guard case let .done(added, triggers, note) = model.stage else {
                Issue.record("Expected a report")
                return
            }
            #expect(added == 1 && triggers == 0)
            #expect(note?.contains("1 profile shortcut") == true)
            #expect(note?.contains("50 are already waiting") == true)
            #expect(HotkeyBindingStore.actions.rawBindings() == held)
            #expect(HotkeyBindingStore.profiles.rawBindings().isEmpty)
            #expect(manager.profiles.map(\.name) == ["Desk"])
        }
    }

    @Test("A partial write keeps the prefix once, reports the missing profiles and leaves triggers alone")
    func partialWrite() throws {
        try ProfileTestDirectory.withManager(seeding: ["Existing"]) { manager, folder in
            let shortcut = try JSONEncoder().encode(key)
            let entries = [entry("First", shortcut: shortcut), entry("Second"), entry("Third")]
            let model = try sheet(entries, manager: manager, trigger: true) { _ in
                Issue.record("A partial import must not submit trigger drafts")
                return .init()
            }
            ProfileManager.$beforeImportWrite.withValue({ name in
                if name == "Second" { throw CocoaError(.fileWriteOutOfSpace) }
            }) { model.apply() }
            model.apply()
            #expect(manager.profiles.map(\.name) == ["Existing", "First"])
            let reloaded = ProfileManager(profilesDirectory: folder)
            #expect(reloaded.profiles.map(\.id) == manager.profiles.map(\.id))
            let first = try #require(reloaded.profiles.last?.id)
            #expect(try reloaded.loadProfile(id: first).name == "First")
            #expect(ProfileApplyShortcuts().shortcut(for: first) == shortcut)
            guard case let .done(added, triggers, note) = model.stage else {
                Issue.record("Expected a report")
                return
            }
            #expect(added == 1 && triggers == 0)
            #expect(note?.contains("after 1 of 3 profiles") == true)
            #expect(note?.contains("No triggers were added") == true)
        }
    }

    @Test("A failed first write leaves the preview retryable and a clean retry has no warning")
    func firstWriteFails() throws {
        try ProfileTestDirectory.withManager(seeding: []) { manager, _ in
            let model = try sheet([entry("Desk")], manager: manager)
            ProfileManager.$beforeImportWrite.withValue({ _ in throw CocoaError(.fileWriteOutOfSpace) }) { model.apply() }
            #expect(manager.profiles.isEmpty)
            guard case .preview = model.stage else {
                Issue.record("Expected a retry")
                return
            }
            model.apply()
            #expect(model.stage == .done(profileCount: 1))
            #expect(manager.profiles.map(\.name) == ["Desk"])
        }
    }

    @Test("A failed profile list save after the last file warns about relaunch and cannot replay the import")
    func manifestFailure() throws {
        try ProfileTestDirectory.withManager(seeding: []) { manager, _ in
            let model = try sheet([entry("Desk")], manager: manager)
            try FileManager.default.removeItem(at: manager.manifestURL)
            try FileManager.default.createDirectory(at: manager.manifestURL, withIntermediateDirectories: false)
            model.apply()
            model.apply()
            #expect(manager.profiles.map(\.name) == ["Desk"])
            guard case let .done(added, _, note) = model.stage else {
                Issue.record("Expected a report")
                return
            }
            #expect(added == 1)
            #expect(note?.contains("couldn’t save the profile list") == true)
        }
    }
}
