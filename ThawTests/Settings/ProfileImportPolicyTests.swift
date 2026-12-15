//
//  ProfileImportPolicyTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw
import ThawModuleKit

/// A profile file can come from anyone, so importing it must stay bounded and switch nothing risky on.
@MainActor
@Suite("Profile import policy", .serialized)
struct ProfileImportPolicyTests {
    private static func makeProfile(named name: String) throws -> Profile {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Profile.self, from: Data(#"{"name": "\#(name)"}"#.utf8))
    }

    private static func bundle(count: Int) throws -> ProfileExportBundle {
        try ProfileExportBundle(entries: (0 ..< count).map { index in
            try ProfileExportEntry(profile: makeProfile(named: "P\(index)"))
        })
    }

    private static func write(_ bundle: ProfileExportBundle, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(bundle).write(to: url)
    }

    @Test("A file with more profiles than the limit is refused")
    func tooManyProfilesAreRefused() throws {
        let bundle = try Self.bundle(count: ProfileImportPolicy.maxEntries + 1)
        #expect(throws: ProfileImportPolicy.ImportError.tooManyProfiles(ProfileImportPolicy.maxEntries + 1)) {
            try ProfileImportPolicy.validate(bundle)
        }
    }

    @Test("The refusal names the file's count and the limit")
    func refusalDescription() throws {
        let count = ProfileImportPolicy.maxEntries + 1
        let description = try #require(ProfileImportPolicy.ImportError.tooManyProfiles(count).errorDescription)
        #expect(description.contains("\(count)"))
        #expect(description.contains("\(ProfileImportPolicy.maxEntries)"))
    }

    @Test("A profile rebuilt from its content and metadata is the same profile")
    func metadataAndContentRoundTrip() throws {
        let source = try Self.makeProfile(named: "Desk")
        let created = Date(timeIntervalSince1970: 1000)
        let modified = Date(timeIntervalSince1970: 2000)
        let profile = Profile(id: source.id, name: "Desk", createdAt: created, modifiedAt: modified, content: source.content)

        let metadata = profile.metadata
        #expect(metadata.id == source.id)
        #expect(metadata.name == "Desk")
        #expect(metadata.createdAt == created)
        #expect(metadata.modifiedAt == modified)
        #expect(profile.hotkeys == source.hotkeys)
        #expect(profile.confirmSpacingRelaunch == source.confirmSpacingRelaunch)
    }

    @Test("Content built without the spacing fields takes their defaults")
    func contentDefaults() throws {
        let source = try Self.makeProfile(named: "Desk").content
        let content = ProfileContent(
            generalSettings: source.generalSettings,
            advancedSettings: source.advancedSettings,
            hotkeys: [:],
            displayConfigurations: [:],
            appearanceConfiguration: source.appearanceConfiguration,
            menuBarLayout: source.menuBarLayout
        )
        #expect(content.globalDisplayConfiguration == Defaults.DefaultValue.globalDisplayConfiguration)
        #expect(content.confirmSpacingRelaunch == Defaults.DefaultValue.confirmSpacingRelaunch)
        #expect(content.unconfirmedSpacingProfileScope == Defaults.DefaultValue.unconfirmedSpacingProfileScope)
        #expect(content.spacingApplyMode == nil)
        #expect(content.automation == nil)
    }

    @Test("A file at the limit is accepted")
    func limitIsAccepted() throws {
        try ProfileImportPolicy.validate(Self.bundle(count: ProfileImportPolicy.maxEntries))
    }

    @Test("Imported content arrives with hooks off and relaunch confirmation on")
    func contentIsMadeSafe() throws {
        var content = try Self.makeProfile(named: "Shared").content
        content.automation = ProfileAutomation(preHook: HookScript(path: "/tmp/pre.sh", isEnabled: true))
        content.confirmSpacingRelaunch = false

        let sanitized = ProfileImportPolicy.sanitized(content)

        #expect(sanitized.automation?.preHook?.isEnabled == false)
        #expect(sanitized.automation?.preHook?.path == "/tmp/pre.sh")
        #expect(sanitized.confirmSpacingRelaunch)
    }

    @Test("Saved orders are cut to the per-section limit")
    func savedOrdersAreCapped() throws {
        let limit = ProfileImportPolicy.maxIdentifiersPerSection
        let long = (0 ..< limit + 50).map { "com.app\($0):item:0" }
        var content = try Self.makeProfile(named: "Big").content
        content.menuBarLayout.savedSectionOrder = ["hidden": long, "visible": ["com.a:x:0"]]
        content.menuBarLayout.itemOrder = ["hidden": long]

        let sanitized = ProfileImportPolicy.sanitized(content)

        #expect(sanitized.menuBarLayout.savedSectionOrder["hidden"] == Array(long.prefix(limit)))
        #expect(sanitized.menuBarLayout.savedSectionOrder["visible"] == ["com.a:x:0"])
        #expect(sanitized.menuBarLayout.itemOrder?["hidden"]?.count == limit)
    }

    @Test("Importing an oversized file writes nothing")
    func oversizedImportWritesNothing() throws {
        try ProfileTestDirectory.withManager(seeding: ["Default"]) { manager, tmp in
            let file = tmp.appendingPathComponent("big.json")
            try Self.write(Self.bundle(count: ProfileImportPolicy.maxEntries + 1), to: file)
            let before = try FileManager.default.contentsOfDirectory(atPath: tmp.path).count

            #expect(throws: ProfileImportPolicy.ImportError.self) {
                try manager.importProfile(from: file)
            }
            #expect(manager.profiles.count == 1)
            #expect(try FileManager.default.contentsOfDirectory(atPath: tmp.path).count == before)
        }
    }

    // MARK: The size and format bounds (SET-008)

    private static func scratchFile(_ contents: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "import-bounds-\(UUID().uuidString).json")
        try contents.write(to: url)
        return url
    }

    /// A bundle's JSON, padded with spaces to exactly `size` bytes.
    private static func padded(_ bundle: ProfileExportBundle, to size: Int) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var data = try encoder.encode(bundle)
        data.append(Data(repeating: UInt8(ascii: " "), count: size - data.count))
        return data
    }

    /// Runs an import of `contents` with the backup requests recorded, and says what it left behind.
    private static func attemptImport(
        _ contents: Data,
        expecting error: ProfileImportPolicy.ImportError
    ) throws {
        let requests = LayoutBackups.BackupRequests()
        let profiles = try ProfileTestDirectory.make(seeding: ["Existing"])
        defer { try? FileManager.default.removeItem(at: profiles) }
        let manager = ProfileManager(profilesDirectory: profiles)
        // The manager holds its app state weakly, and without one it asks for no backup at all.
        let appState = AppState()
        manager.appState = appState
        let file = try scratchFile(contents)
        defer { try? FileManager.default.removeItem(at: file) }
        let before = try FileManager.default.contentsOfDirectory(atPath: profiles.path).sorted()

        LayoutBackups.$asked.withValue(requests) {
            #expect(throws: error) { try manager.importProfile(from: file) }
        }

        #expect(manager.profiles.map(\.name) == ["Existing"], "nothing is added")
        #expect(try FileManager.default.contentsOfDirectory(atPath: profiles.path).sorted() == before, "nothing is written")
        #expect(requests.reasons.isEmpty, "no backup is asked for before the refusal")
        withExtendedLifetime(appState) {}
    }

    @Test("A read stops at the limit: a file one byte over is refused, and one at the limit is read whole")
    func readStopsAtTheLimit() throws {
        let over = try Self.scratchFile(Data(repeating: 1, count: 101))
        let exact = try Self.scratchFile(Data(repeating: 1, count: 100))
        defer {
            try? FileManager.default.removeItem(at: over)
            try? FileManager.default.removeItem(at: exact)
        }
        #expect(throws: ProfileImportPolicy.ImportError.tooLarge) { try ProfileImportPolicy.read(over, limit: 100) }
        #expect(try ProfileImportPolicy.read(exact, limit: 100).count == 100)
    }

    @Test("Contents a newer Rebrab wrote are refused, whatever else they hold, and the current format passes")
    func checkFormatRefusesNewerContents() throws {
        #expect(throws: ProfileImportPolicy.ImportError.newerFormat(3)) { try ProfileImportPolicy.checkFormat(Data(#"{"version":3}"#.utf8)) }
        try ProfileImportPolicy.checkFormat(Data(#"{"version":1,"entries":[]}"#.utf8))
        try ProfileImportPolicy.checkFormat(Data("not json".utf8))
    }

    @Test("A file over the size limit is refused before anything is written or backed up")
    func oversizedFileIsRefusedFirst() throws {
        try Self.attemptImport(Data(repeating: UInt8(ascii: " "), count: ProfileImportPolicy.maxBytes + 1), expecting: .tooLarge)
    }

    @Test("A file at exactly the size limit imports, with its backup asked for")
    func fileAtTheLimitImports() throws {
        let requests = LayoutBackups.BackupRequests()
        let profiles = try ProfileTestDirectory.make(seeding: ["Existing"])
        defer { try? FileManager.default.removeItem(at: profiles) }
        let manager = ProfileManager(profilesDirectory: profiles)
        let appState = AppState()
        manager.appState = appState
        let file = try Self.scratchFile(Self.padded(Self.bundle(count: 1), to: ProfileImportPolicy.maxBytes))
        defer { try? FileManager.default.removeItem(at: file) }

        try LayoutBackups.$asked.withValue(requests) { try manager.importProfile(from: file) }

        #expect(manager.profiles.map(\.name) == ["Existing", "P0"])
        #expect(requests.reasons == [.beforeImport])
        withExtendedLifetime(appState) {}
    }

    @Test("A newer format is refused before anything is written or backed up, even when its body can't be decoded")
    func newerFormatIsRefusedFirst() throws {
        try Self.attemptImport(Data(#"{"version": 2, "entries": [{"profile": 5, "futureField": true}]}"#.utf8), expecting: .newerFormat(2))
        var bundle = try Self.bundle(count: 1)
        bundle.version = ProfileExportBundle.supportedVersion + 1
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try Self.attemptImport(encoder.encode(bundle), expecting: .newerFormat(ProfileExportBundle.supportedVersion + 1))
    }

    @Test("The current format imports, and a file that isn't a profiles file keeps the decoder's own error")
    func currentFormatImportsAndGarbageIsNotAFormatError() throws {
        try ProfileTestDirectory.withManager(seeding: ["Existing"]) { manager, tmp in
            let file = tmp.appendingPathComponent("current.json")
            let bundle = try Self.bundle(count: 1)
            #expect(bundle.version == ProfileExportBundle.supportedVersion)
            try Self.write(bundle, to: file)
            try manager.importProfile(from: file)
            #expect(manager.profiles.map(\.name) == ["Existing", "P0"])

            let garbage = tmp.appendingPathComponent("garbage.json")
            try Data("not json".utf8).write(to: garbage)
            do {
                try manager.importProfile(from: garbage)
                Issue.record("garbage was imported")
            } catch let error as ProfileImportPolicy.ImportError {
                Issue.record("garbage is not a size or format refusal: \(error)")
            } catch {}
        }
    }

    @Test("The Profiles page action refuses oversized or newer contents, and adds nothing")
    func pageActionRefusesFirst() throws {
        try ProfileTestDirectory.withManager(seeding: ["Existing"]) { manager, _ in
            let performer = ProfilePagePerformer(profileManager: manager, appState: AppState())
            #expect(throws: ProfileImportPolicy.ImportError.tooLarge) {
                try performer.perform(.importFile(Data(repeating: UInt8(ascii: " "), count: ProfileImportPolicy.maxBytes + 1)))
            }
            #expect(throws: ProfileImportPolicy.ImportError.newerFormat(9)) {
                try performer.perform(.importFile(Data(#"{"version": 9}"#.utf8)))
            }
            #expect(manager.profiles.map(\.name) == ["Existing"])
        }
    }

    @Test("The refusals say what is wrong in words")
    func refusalsAreWorded() throws {
        #expect(try #require(ProfileImportPolicy.ImportError.tooLarge.errorDescription).contains("too large"))
        let newer = try #require(ProfileImportPolicy.ImportError.newerFormat(7).errorDescription)
        #expect(newer.contains("7"))
    }

    @Test("An import stores capped orders and reconciles display ownership in one pass")
    func importStoresSanitizedProfiles() throws {
        try ProfileTestDirectory.withManager(seeding: ["Existing"]) { manager, tmp in
            let existing = try #require(manager.profiles.first?.id)
            manager.setAssociatedDisplay(uuid: "DISPLAY-A", displayName: "Studio", forProfileID: existing)

            var first = try Self.makeProfile(named: "First")
            first.menuBarLayout.savedSectionOrder = ["hidden": (0 ..< 5000).map { "com.app\($0):item:0" }]
            let second = try Self.makeProfile(named: "Second")
            let bundle = ProfileExportBundle(entries: [
                ProfileExportEntry(profile: first, associatedDisplayUUID: "DISPLAY-A", associatedDisplayName: "Studio"),
                ProfileExportEntry(profile: second, associatedDisplayUUID: "DISPLAY-A", associatedDisplayName: "Studio"),
            ])
            let file = tmp.appendingPathComponent("bundle.json")
            try Self.write(bundle, to: file)

            try manager.importProfile(from: file)

            #expect(manager.profiles.map(\.name) == ["Existing", "First", "Second"])
            #expect(manager.profiles.filter { $0.associatedDisplayUUID == "DISPLAY-A" }.map(\.name) == ["Second"])
            let storedFirst = try #require(manager.profiles.first { $0.name == "First" })
            let loaded = try manager.loadProfile(id: storedFirst.id)
            #expect(loaded.menuBarLayout.savedSectionOrder["hidden"]?.count == ProfileImportPolicy.maxIdentifiersPerSection)

            let reloaded = ProfileManager(profilesDirectory: tmp)
            #expect(reloaded.profiles.map(\.name) == ["Existing", "First", "Second"])
            #expect(reloaded.profiles.first { $0.associatedDisplayUUID == "DISPLAY-A" }?.name == "Second")
        }
    }
}
