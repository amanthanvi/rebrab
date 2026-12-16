//
//  ProfileImportFlowTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// The sheet's state: choose a source, see the preview, and apply only on the person's say.
@MainActor
@Suite("Import from another app flow", .serialized, .windowsOffDesktop)
struct ProfileImportFlowTests {
    /// What a fake surroundings did, for checking nothing was written early.
    @MainActor
    final class Recorder {
        var applied: [Data] = []
        var chosenFileSource: MenuBarAppImportSource?
        var base: ProfileContent?
        var applyResult = true
        var missingReport = false
        var writtenDrafts: [[Bartender7TriggerDraft]] = []
        var writeResult: ImportedTriggerDraftsWriter.WriteResult?
    }

    private static func makeModel(
        recorder: Recorder,
        installed: @escaping @MainActor (MenuBarAppImportSource) throws -> MenuBarAppImport = { _ in throw MenuBarAppImportError.nothingToImport(.ice) },
        file: URL? = URL(filePath: "/synthetic/file"),
        ready: Bool = true
    ) -> ProfileImportModel {
        let model = ProfileImportModel(services: .init(
            detect: { source in
                MenuBarAppImportReader.Detection(appInstalled: source == .ice, hasSettings: source == .ice)
            },
            readInstalled: { source, base in
                recorder.base = base
                return try installed(source)
            },
            readFile: { _, source, base in
                recorder.base = base
                return try SaneBarImporter.makeImport(exportFile: ImportFixtures.saneBarExport(), base: base).with(source: source)
            },
            chooseFile: { source in
                recorder.chosenFileSource = source
                return file
            },
            apply: { data, done in
                recorder.applied.append(data)
                let bundle = try? ThawProfileImporter.decoder().decode(ProfileExportBundle.self, from: data)
                if recorder.missingReport { return done(.unconfirmed) }
                done(recorder.applyResult ? .reported(.init(added: bundle?.entries.count ?? 0)) : .notStarted)
            },
            writeTriggerDrafts: { drafts in
                recorder.writtenDrafts.append(drafts)
                return recorder.writeResult ?? .init(kept: drafts.count)
            }
        ))
        if ready {
            model.receiveCurrentSetup(Bartender7ProfileTemplate.defaultBase)
        }
        return model
    }

    private static func iceImport() throws -> MenuBarAppImport {
        try IceImporter.makeImport(domain: ImportFixtures.iceDomain())
    }

    @Test("Choosing a source previews it and writes nothing")
    func previewWritesNothing() throws {
        let recorder = Recorder()
        let model = Self.makeModel(recorder: recorder, installed: { _ in try Self.iceImport() })
        model.receiveCurrentSetup(Bartender7ProfileTemplate.defaultBase)
        model.chooseInstalled(.ice)
        guard case let .preview(preview) = model.stage else {
            Issue.record("Expected a preview, got \(model.stage)")
            return
        }
        #expect(preview.source == .ice)
        #expect(preview.profiles.map(\.name) == ["Ice"])
        #expect(preview.importedCount > 0)
        #expect(preview.notImportedCount > 0)
        #expect(recorder.applied.isEmpty)
    }

    @Test("Applying hands the profile import path an export file's contents, once")
    func applyImports() throws {
        let recorder = Recorder()
        let model = Self.makeModel(recorder: recorder, installed: { _ in try Self.iceImport() })
        model.chooseInstalled(.ice)
        model.apply()
        #expect(model.stage == .done(profileCount: 1))
        #expect(recorder.applied.count == 1)
        let bundle = try ThawProfileImporter.decoder().decode(ProfileExportBundle.self, from: #require(recorder.applied.first))
        #expect(bundle.entries.map(\.profile.name) == ["Ice"])
        model.apply()
        #expect(recorder.applied.count == 1)
    }

    @Test("A missing import report ends the preview without replaying the file or writing trigger drafts")
    func missingImportReport() throws {
        let recorder = Recorder()
        recorder.missingReport = true
        let model = Self.makeModel(recorder: recorder, installed: { _ in try Self.iceImport() })
        model.chooseInstalled(.ice)
        model.apply()
        #expect(model.stage == .unconfirmed)
        model.apply()
        #expect(recorder.applied.count == 1)
        #expect(recorder.writtenDrafts.isEmpty)
    }

    @Test("A failed apply returns to the preview so the person can try again")
    func failedApply() throws {
        let recorder = Recorder()
        recorder.applyResult = false
        let model = Self.makeModel(recorder: recorder, installed: { _ in try Self.iceImport() })
        model.chooseInstalled(.ice)
        model.apply()
        guard case .preview = model.stage else {
            Issue.record("Expected the preview again, got \(model.stage)")
            return
        }
    }

    @Test("A source that can't be read says why and stays on the list")
    func readFailure() {
        let recorder = Recorder()
        let model = Self.makeModel(recorder: recorder)
        model.chooseInstalled(.ice)
        #expect(model.stage == .choosing)
        #expect(model.errorMessage == MenuBarAppImportError.nothingToImport(.ice).errorDescription)
    }

    @Test("A chosen file is read for the source it was chosen for")
    func chosenFile() {
        let recorder = Recorder()
        let model = Self.makeModel(recorder: recorder)
        model.chooseFile(for: .saneBar)
        #expect(recorder.chosenFileSource == .saneBar)
        guard case .preview = model.stage else {
            Issue.record("Expected a preview, got \(model.stage)")
            return
        }
    }

    @Test("Cancelling the file panel changes nothing")
    func cancelledFile() {
        let model = Self.makeModel(recorder: Recorder(), file: nil)
        model.chooseFile(for: .saneBar)
        #expect(model.stage == .choosing)
        #expect(model.errorMessage == nil)
    }

    @Test("Back from the preview returns to the list and drops the preview")
    func backToList() throws {
        let model = Self.makeModel(recorder: Recorder(), installed: { _ in try Self.iceImport() })
        model.chooseInstalled(.ice)
        model.goBack()
        #expect(model.stage == .choosing)
        model.apply()
        #expect(model.stage == .choosing)
    }

    @Test("The current setup the app gave is what the import lays settings over")
    func baseIsPassedOn() throws {
        let recorder = Recorder()
        var content = Bartender7ProfileTemplate.defaultBase
        content.advancedSettings.tooltipDelay = 4
        let model = Self.makeModel(recorder: recorder, installed: { _ in try Self.iceImport() }, ready: false)
        #expect(!model.isReady)
        model.receiveCurrentSetup(content)
        #expect(model.isReady)
        model.chooseInstalled(.ice)
        #expect(recorder.base?.advancedSettings.tooltipDelay == 4)
    }

    @Test("Without the current setup nothing is read and the sheet says why")
    func missingSetupBlocksReading() {
        let recorder = Recorder()
        let model = Self.makeModel(recorder: recorder, installed: { _ in try Self.iceImport() }, ready: false)
        model.receiveCurrentSetup(nil)
        #expect(!model.isReady)
        #expect(model.errorMessage != nil)
        model.chooseInstalled(.ice)
        model.chooseFile(for: .saneBar)
        #expect(model.stage == .choosing)
        #expect(recorder.chosenFileSource == nil)
        #expect(recorder.base == nil)
        model.receiveCurrentSetup(Bartender7ProfileTemplate.defaultBase)
        #expect(model.isReady)
        #expect(model.errorMessage == nil)
    }

    @Test("A source that set no layout previews as keeping the current layout")
    func previewKeepsLayout() throws {
        var base = Bartender7ProfileTemplate.defaultBase
        base.menuBarLayout.itemOrder = ["visible": [ImportFixtures.canonical("com.example.visible:Item")]]
        let ice = try MenuBarAppImportPreview(IceImporter.makeImport(domain: ImportFixtures.iceDomain(), base: base))
        #expect(ice.profiles.first?.itemCount == 0)
    }

    @Test("A Bartender 6 domain listed before a Bartender 7 one doesn't hide it")
    func bartender7DomainIsFoundPastBartender6() {
        var seven = ImportFixtures.bartender6Domain()
        seven["GoldenGateProfileSchemaVersion"] = 1
        let found = MenuBarAppImportReader.firstBartender7Domain(in: [ImportFixtures.bartender6Domain(), seven])
        #expect(found?["GoldenGateProfileSchemaVersion"] != nil)
        #expect(MenuBarAppImportReader.firstBartender7Domain(in: [ImportFixtures.bartender6Domain()]) == nil)
    }

    @Test("Detection is kept per source, and an unseen source reads as not found")
    func detection() {
        let model = Self.makeModel(recorder: Recorder())
        model.detectSources()
        #expect(model.detection(for: .ice).hasSettings)
        #expect(!model.detection(for: .saneBar).appInstalled)
    }

    // MARK: The profile import path

    @Test("What an import produces goes through the profile import path and lands as profiles")
    func importedBundleLoads() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "ImportFlowTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = ProfileManager(profilesDirectory: directory)
        let file = directory.appending(path: "incoming.json")
        let result = try Bartender6Importer.makeImport(domain: ImportFixtures.bartender6Domain(), environment: ImportFixtures.environment)
        try result.exportData().write(to: file)

        try manager.importProfile(from: file)

        #expect(manager.profiles.map(\.name) == ["Work", "Travel"])
        let work = try manager.loadProfile(id: #require(manager.profiles.first?.id))
        #expect(work.menuBarLayout.itemOrder?["hidden"]?.count == 2)
        #expect(work.confirmSpacingRelaunch)
    }

    @Test("The preview groups the report by area and counts both outcomes")
    func previewGroups() throws {
        let preview = try MenuBarAppImportPreview(Self.iceImport())
        #expect(preview.groups.contains { $0.area == .behavior && !$0.imported.isEmpty })
        #expect(preview.groups.contains { $0.area == .layout && !$0.notImported.isEmpty })
        #expect(preview.importedCount == preview.groups.reduce(0) { $0 + $1.imported.count })
        #expect(preview.notImportedCount == preview.groups.reduce(0) { $0 + $1.notImported.count })
        #expect(preview.profiles.first?.itemCount == 0)
    }

    @Test("Trigger drafts are left for the Triggers module once the profiles are added, and not before or when that fails")
    func triggerDraftsFollowTheProfiles() throws {
        let recorder = Recorder()
        let model = Self.makeModel(recorder: recorder, installed: { _ in try Self.bartenderWithATrigger() })
        model.chooseInstalled(.bartender6)
        #expect(recorder.writtenDrafts.isEmpty, "Previewing writes nothing")
        recorder.applyResult = false
        model.apply()
        #expect(recorder.writtenDrafts.isEmpty, "A failed apply leaves no drafts")
        recorder.applyResult = true
        model.apply()
        #expect(recorder.writtenDrafts.count == 1)
        #expect(recorder.writtenDrafts.first?.first?.conditions == [.appRunning(bundleID: "com.example.visible", name: "visible")])
        #expect(recorder.writtenDrafts.first?.allSatisfy { !$0.isEnabled } == true)
    }

    private static func triggersOnlyImport(drafts: Int = 1) -> MenuBarAppImport {
        var report = Bartender7ImportReport()
        report.imported(.triggers, "When the app runs", note: Bartender7ImportReason.triggerReview)
        let made = (0 ..< drafts).map { index in
            Bartender7TriggerDraft(
                appBundleID: "com.example.app\(index)", appName: "App \(index)",
                targets: [.init(id: "com.example.hidden:Item\(index)", name: "Item \(index)")]
            )
        }
        return MenuBarAppImport(source: .bartender7, bundle: ProfileExportBundle(entries: []), report: report, triggerDrafts: made)
    }

    @Test("An import with trigger drafts and no profiles can be applied; one with neither can't")
    func triggersOnlyCanApply() {
        #expect(MenuBarAppImportPreview(Self.triggersOnlyImport()).canApply)
        #expect(MenuBarAppImportPreview(Self.triggersOnlyImport(drafts: 0)).canApply == false)
    }

    @Test("Applying a triggers-only import writes its drafts at once, without the profile import path")
    func triggersOnlyApply() {
        let recorder = Recorder()
        let model = Self.makeModel(recorder: recorder, installed: { _ in Self.triggersOnlyImport(drafts: 2) })
        model.chooseInstalled(.bartender7)
        model.apply()
        #expect(recorder.applied.isEmpty)
        #expect(recorder.writtenDrafts.map(\.count) == [2])
        #expect(model.stage == .done(profileCount: 0, triggerCount: 2, note: nil))
    }

    @Test("When the writer left some out, the done stage carries its note")
    func doneCarriesTheNote() throws {
        let recorder = Recorder()
        recorder.writeResult = .init(kept: 0, droppedForLimit: 3, keyIsFull: true)
        let model = Self.makeModel(recorder: recorder, installed: { _ in Self.triggersOnlyImport(drafts: 3) })
        model.chooseInstalled(.bartender7)
        model.apply()
        let note = try #require(recorder.writeResult?.note)
        #expect(note.contains("50 are already waiting for the Triggers module"))
        #expect(model.stage == .done(profileCount: 0, triggerCount: 0, note: note))
        // The same holds beside profiles.
        let withProfiles = Self.makeModel(recorder: recorder, installed: { _ in try Self.bartenderWithATrigger() })
        withProfiles.chooseInstalled(.bartender6)
        guard case let .preview(preview) = withProfiles.stage else {
            Issue.record("Expected a preview, got \(withProfiles.stage)")
            return
        }
        withProfiles.apply()
        #expect(preview.profileCount > 0)
        #expect(withProfiles.stage == .done(profileCount: preview.profileCount, triggerCount: 0, note: note))
    }

    private static func bartenderWithATrigger() throws -> MenuBarAppImport {
        var domain = ImportFixtures.bartender6Domain()
        domain["TriggerSettings"] = [
            "t1": [
                "name": "When the app runs",
                "type": ["App"],
                "triggerSpecificDict": ["AppBundleIdentifier": "com.example.visible", "When": "Running"],
                "menuBarItemsToActivate": ["com.example.hidden-Item-0": "Item"],
            ],
        ]
        return try Bartender6Importer.makeImport(domain: domain, environment: ImportFixtures.environment)
    }

    @Test("A Bartender 6 import previews the shared overflow fallback and carries it on each profile")
    func overflowSwitchFromBartender6() throws {
        var domain = ImportFixtures.bartender6Domain()
        domain["GoldenGateBartenderBarAutoEnablesForOverflow"] = true
        domain["bartenderBar.autoEnablesForOverflow"] = true
        let result = try Bartender6Importer.makeImport(domain: domain, environment: ImportFixtures.environment)
        let preview = MenuBarAppImportPreview(result)
        let bar = try #require(preview.groups.first { $0.area == .bartenderBar })
        #expect(!result.bundle.entries.isEmpty)
        #expect(result.bundle.entries.allSatisfy { $0.profile.generalSettings.useThawBarOnNativeOverflow == true })
        for key in ["GoldenGateBartenderBarAutoEnablesForOverflow", "bartenderBar.autoEnablesForOverflow"] {
            let line = try #require(bar.imported.first { $0.subject == key })
            #expect(line.outcome.detail?.key == "Uses the Rebrab Bar to reveal hidden items when macOS shows overflow.")
        }
    }

    @Test("A trigger the import can make is previewed as added switched off; the other unwritten items stay not applied")
    func notAppliedItems() throws {
        var domain = ImportFixtures.bartender6Domain()
        domain["launchAtLogin.isEnabled"] = true
        domain["TriggerSettings"] = [
            "t1": [
                "name": "When the app runs",
                "type": ["App"],
                "triggerSpecificDict": ["AppBundleIdentifier": "com.example.visible", "When": "Running"],
                "menuBarItemsToActivate": ["com.example.hidden-Item-0": "Item"],
            ],
        ]
        let result = try Bartender6Importer.makeImport(domain: domain, environment: ImportFixtures.environment)
        #expect(result.report.outcome(for: "launchAtLogin.isEnabled") == .notImported(reason: Bartender7ImportReason.notInProfiles))
        #expect(result.report.outcome(for: "When the app runs") == .imported(note: Bartender7ImportReason.triggerReview))
        #expect(result.triggerDrafts.first?.conditions == [.appRunning(bundleID: "com.example.visible", name: "visible")])
    }
}

private extension MenuBarAppImport {
    func with(source: MenuBarAppImportSource) -> MenuBarAppImport {
        var copy = self
        copy.source = source
        return copy
    }
}
