//
//  OnboardingImportOfferTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Thaw

/// ONB-015: onboarding offers the import sheet when another menu bar app's settings are on this Mac, and opens it
/// on what the first would bring over. Detection is faked or read from a fixture file, never this Mac's apps.
@MainActor
@Suite("Onboarding offers to import another app's setup", .serialized, .scratchDefaults)
struct OnboardingImportOfferTests {
    private typealias Detection = MenuBarAppImportReader.Detection

    @Test("The offer names only the apps whose settings can be read, in the import sheet's order")
    func sourcesFound() {
        let detections: [MenuBarAppImportSource: Detection] = [
            .ice: Detection(appInstalled: true, hasSettings: true),
            .bartender6: Detection(appInstalled: true, hasSettings: false),
            .bartender7: Detection(appInstalled: false, hasSettings: true),
            .saneBar: Detection(appInstalled: true, hasSettings: false),
        ]
        #expect(OnboardingImportOffer.sources(in: detections) == [.bartender7, .ice])
        #expect(OnboardingImportOffer.sources(in: [:]).isEmpty)
    }

    @Test("The offer comes after the welcome only when an app was found, and access follows it unless granted")
    func steps() {
        #expect(OnboardingImportOffer.step(afterWelcome: true, skipsAccessStep: false) == .importOffer)
        #expect(OnboardingImportOffer.step(afterWelcome: true, skipsAccessStep: true) == .importOffer)
        #expect(OnboardingImportOffer.step(afterWelcome: false, skipsAccessStep: false) == .access)
        #expect(OnboardingImportOffer.step(afterWelcome: false, skipsAccessStep: true) == .done)
        #expect(OnboardingImportOffer.step(afterImportOffer: false) == .access)
        #expect(OnboardingImportOffer.step(afterImportOffer: true) == .done)
    }

    @Test("A Debug launch's fixture names its file and app, Bartender 7 unless another is named")
    func fixtureArguments() throws {
        #expect(OnboardingImportOffer.fixture(in: ["Rebrab"], environment: [:]) == nil)
        #expect(OnboardingImportOffer.fixture(in: ["Rebrab", OnboardingImportOffer.fixtureArgument], environment: [:]) == nil)
        let plain = try #require(OnboardingImportOffer.fixture(in: ["Rebrab", OnboardingImportOffer.fixtureArgument, "/tmp/b7.plist"], environment: [:]))
        #expect(plain.url.path == "/tmp/b7.plist")
        #expect(plain.source == .bartender7)
        let ice = try #require(OnboardingImportOffer.fixture(in: [
            "Rebrab", OnboardingImportOffer.fixtureArgument, "/tmp/ice.plist", OnboardingImportOffer.fixtureSourceArgument, "ice",
        ], environment: [:]))
        #expect(ice.source == .ice)
    }

    @Test("The settings process, started without the app's arguments, finds the fixture in the environment it inherits")
    func fixtureEnvironment() throws {
        let environment = [OnboardingImportOffer.fixtureVariable: "/tmp/ice.plist", OnboardingImportOffer.fixtureSourceVariable: "ice"]
        let inherited = try #require(OnboardingImportOffer.fixture(in: ["Rebrab Settings"], environment: environment))
        #expect(inherited.url.path == "/tmp/ice.plist")
        #expect(inherited.source == .ice)
        let argued = try #require(OnboardingImportOffer.fixture(
            in: ["Rebrab", OnboardingImportOffer.fixtureArgument, "/tmp/b7.plist"],
            environment: environment
        ))
        #expect(argued.url.path == "/tmp/b7.plist", "an argument wins over the environment")
        #expect(argued.source == .ice)
    }

    @Test("With a fixture, only its app is found, and reading it reads the file, so nothing on this Mac is read")
    func fixtureServices() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "OnboardingImportOfferTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "Bartender 7.plist")
        try ImportFixtures.plist(Bartender7Fixtures.simpleLayoutDomain()).write(to: file)

        let services = OnboardingImportOffer.services(
            arguments: ["Rebrab", OnboardingImportOffer.fixtureArgument, file.path],
            environment: [:],
            chooseFile: { _ in nil },
            apply: { _, done in done(.notStarted) }
        )
        for source in MenuBarAppImportSource.allCases {
            let detection = services.detect(source)
            #expect(detection.canReadInstalled == (source == .bartender7), "\(source.displayName)")
        }
        let read = try services.readInstalled(.bartender7, Bartender7ProfileTemplate.defaultBase)
        #expect(read.source == .bartender7)
        #expect(!MenuBarAppImportPreview(read).profiles.isEmpty)
        #expect(throws: MenuBarAppImportError.nothingToImport(.ice)) {
            try services.readInstalled(.ice, Bartender7ProfileTemplate.defaultBase)
        }

        let missing = OnboardingImportOffer.services(
            arguments: ["Rebrab", OnboardingImportOffer.fixtureArgument, directory.appending(path: "none.plist").path],
            environment: [:],
            chooseFile: { _ in nil },
            apply: { _, done in done(.notStarted) }
        )
        #expect(!missing.detect(.bartender7).canReadInstalled, "a fixture that isn't there offers nothing")
    }

    @Test("A matching display or Space cannot activate a profile imported during onboarding", arguments: [false, true])
    func reviewBeforeApplying(file: Bool) async throws {
        var candidate = try Bartender7Fixtures.makeImport(domain: Bartender7Fixtures.presetDomain()).appImport(as: .bartender7)
        let display = try #require(candidate.bundle.entries.last?.associatedDisplayUUID)
        candidate.bundle.entries[0].associatedSpaceKey = "space-A"
        candidate.bundle.entries[0].associatedSpaceName = "Work"
        try #require(candidate.bundle.entries[1].applyShortcut != nil)
        var bytes: Data?
        var services = OnboardingImportOffer.services(
            arguments: [], environment: [:], chooseFile: { _ in URL(filePath: "/fixture") },
            apply: { data, done in
                bytes = data
                done(.reported(.init(added: 2)))
            }
        )
        services.readInstalled = { _, _ in candidate }
        services.readFile = { _, _, _ in candidate }
        services.writeTriggerDrafts = { _ in .init() }
        let model = ProfileImportModel(services: services)
        model.receiveCurrentSetup(Bartender7ProfileTemplate.defaultBase)
        if file { model.chooseFile(for: .bartender7) } else { model.chooseInstalled(.bartender7) }
        guard case let .preview(preview) = model.stage else {
            Issue.record("Expected a reviewable import")
            return
        }
        #expect(preview.profiles.count == 2 && !preview.profiles.contains(where: \.followsDisplay))
        #expect(preview.groups.flatMap(\.notImported).contains { $0.outcome == .notImported(reason: .setAfterSetup) })
        #expect(preview.groups.flatMap(\.notImported).contains { $0.outcome == .notImported(reason: .shortcutAfterSetup) })
        #expect(MenuBarAppImportPreview(candidate).profiles.last?.followsDisplay == true)
        model.apply()

        let directory = try ProfileTestDirectory.make(seeding: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = ProfileManager(profilesDirectory: directory)
        let data = try #require(bytes)
        let payload = try ThawProfileImporter.decoder().decode(ProfileExportBundle.self, from: data)
        #expect(payload.entries.allSatisfy { $0.applyShortcut == nil })
        let imported = try writer.importProfile(fromContents: data)
        #expect(imported.added == 2)
        let launch = try ProfileManagerFocusRestoreTests.Harness(seeding: [], directory: directory, launching: true)
        launch.displayUUID = display
        #expect(launch.manager.profiles.count == 2)
        #expect(launch.manager.profiles.allSatisfy { $0.associatedDisplayUUID == nil && $0.associatedSpaceKey == nil })
        await ProfileManager.$automaticSwitchRecorder.withValue({ launch.switches.append(($0, $1)) }) {
            await launch.manager.applyStartupProfile()
            await launch.settle()
        }
        #expect(launch.manager.activeProfileID == nil && launch.switches.isEmpty)
    }

    @Test("Import previews the first app over defaults before access, without adding a profile")
    func previewsFirst() throws {
        var applied = 0
        var read: [MenuBarAppImportSource] = []
        let model = ProfileImportModel(services: .init(
            detect: { _ in Detection(appInstalled: true, hasSettings: true) },
            readInstalled: { source, base in
                read.append(source)
                #expect(base?.menuBarLayout.itemOrder == nil)
                #expect(base?.globalDisplayConfiguration == .defaultConfiguration, "imports over the default setup")
                return try Bartender7Importer.makeImport(
                    domain: Bartender7Fixtures.simpleLayoutDomain(),
                    environment: MenuBarAppImportReader.environment(for: [:], base: base)
                ).appImport(as: source)
            },
            readFile: { _, _, _ in throw MenuBarAppImportError.unreadable },
            chooseFile: { _ in nil },
            apply: { _, done in
                applied += 1
                done(.reported(.init(added: 1)))
            }
        ))
        model.detectSources()

        let canUseDefaults = OnboardingImportOffer.canImportOverDefaults(replayRequested: false)
        #expect(canUseDefaults)
        OnboardingImportOffer.previewFirst([.bartender7, .ice], in: model, currentSetup: nil, canImportOverDefaults: canUseDefaults)
        #expect(read == [.bartender7])
        guard case let .preview(preview) = model.stage else {
            Issue.record("the sheet opens on the preview")
            return
        }
        #expect(preview.source == .bartender7)
        #expect(applied == 0, "previewing adds no profile")
        #expect(OnboardingImportOffer.Outcome(stage: model.stage) == .pending)
        model.apply()
        #expect(applied == 1)
        #expect(OnboardingImportOffer.Outcome(stage: model.stage) == .profilesAdded)
    }

    @Test("Only a confirmed profile write offers review, including a partial import")
    func confirmedProfiles() {
        typealias Outcome = OnboardingImportOffer.Outcome
        #expect(Outcome(stage: .choosing) == .pending)
        #expect(Outcome(stage: .unconfirmed) == .finished)
        #expect(Outcome(stage: .done(profileCount: 0, triggerCount: 1)) == .finished)
        #expect(Outcome(stage: .done(profileCount: 1, note: "Partial import")) == .profilesAdded)
    }

    enum RepeatWelcome: Sendable {
        case replay, upgrade, afterReset
    }

    @Test("A repeat welcome imports a display-linked preset over the live setup",
          arguments: [RepeatWelcome.replay, .upgrade, .afterReset])
    func replayPreservesDisplayBoundProfileBase(_ reason: RepeatWelcome) throws {
        Defaults.set(reason == .afterReset, forKey: .hasCompletedFirstLaunch)
        Defaults.set(reason == .upgrade, forKey: .hasSeenOnboarding)
        let canUseDefaults = OnboardingImportOffer.canImportOverDefaults(replayRequested: reason == .replay)
        let display = "00000000-0000-4000-8000-00000000D15A"
        let customNames = ["com.example:item": "Saved name"]
        let configured = DisplayThawBarConfiguration.defaultConfiguration.withItemSpacingOffset(5)
        var live = Bartender7ProfileTemplate.defaultBase
        live.displayConfigurations = [display: configured]
        live.menuBarLayout.customNames = customNames
        var loaded: ProfileExportEntry?
        let model = ProfileImportModel(services: .init(
            detect: { _ in Detection(appInstalled: true, hasSettings: true) },
            readInstalled: { _, base in
                let result = try Bartender7Fixtures.makeImport(domain: Bartender7Fixtures.presetDomain(), environment: .init(base: base))
                loaded = result.bundle.entries.first { $0.associatedDisplayUUID == display }
                return result.appImport(as: .bartender7)
            },
            readFile: { _, _, _ in throw MenuBarAppImportError.unreadable },
            chooseFile: { _ in nil },
            apply: { _, done in done(.reported(.init(added: 1))) }
        ))
        model.detectSources()

        OnboardingImportOffer.previewFirst([.bartender7], in: model, currentSetup: nil, canImportOverDefaults: canUseDefaults)
        #expect(!model.isReady)
        #expect(loaded == nil)

        OnboardingImportOffer.previewFirst([.bartender7], in: model, currentSetup: live, canImportOverDefaults: canUseDefaults)

        let imported = try #require(loaded)
        #expect(imported.associatedDisplayUUID == display)
        #expect(imported.profile.displayConfigurations[display] == configured)
        #expect(imported.profile.menuBarLayout.customNames == customNames)
    }

    @Test("The offer page draws, naming the apps found", .requiresDrawing)
    func offerDraws() throws {
        var continued = false
        let size = CGSize(width: ThawOnboardingWindowMetrics.width, height: 640)
        let page = OnboardingImportView(sources: [.bartender7, .ice], onContinue: { _ in continued = true }, remote: nil)
            .environment(AppState())
            .frame(width: size.width, height: size.height)
        let render = OffscreenRender(AnyView(page), size: size)
        #expect(try render.pixels().hasInk)
        #expect(render.host.fittingSize.height <= 700)
        #expect(!continued)
    }
}
