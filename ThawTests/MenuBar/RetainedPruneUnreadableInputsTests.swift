//
//  RetainedPruneUnreadableInputsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

/// Wringer 02#3 and 05#2: the retained-snapshot prune drops the snapshot of an app gone for 30 days unless a saved profile or an
/// item group still names it. With an unreadable group document the in-memory group set is empty, not "no groups", so the
/// prune would drop the snapshot of a member the saved groups still name. It must get no reference set at all instead (nil skips
/// the prune), and the same holds when the profile list failed to load.
@MainActor
@Suite("The retained-snapshot prune with unreadable references", .serialized, .scratchDefaults)
struct RetainedPruneUnreadableInputsTests {
    /// The mechanisms these tests build read their hiding mode from a scratch suite, never `.standard`.
    private let suites = ScratchSuites(prefix: "RetainedPruneUnreadableInputsTests")
    private static let member = "com.example.gone:Member"
    private static let other = "com.example.gone:Other"
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// The retained keys this prune would drop given what a saved-layout reference set says: both are 40 days unseen, from an
    /// app that isn't installed, and not drawn.
    private static func expired(given saved: Set<String>) -> Set<String> {
        RetainedSnapshotPrune.expired(
            retained: [member, other],
            lastSeen: [member: now.addingTimeInterval(-40 * 86400), other: now.addingTimeInterval(-40 * 86400)],
            drawn: [],
            savedLayoutIdentifiers: saved,
            now: now,
            isInstalled: { _ in false }
        )
    }

    private func scratchDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    @Test("An unreadable group document is no reference set, where its empty in-memory set would drop a member's snapshot")
    func unreadableGroupsSkipThePrune() throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        Defaults.set(Data("broken".utf8), forKey: .menuBarItemGroups)
        let groups = MenuBarItemGroupManager()
        let profiles = ProfileManager(profilesDirectory: directory)

        #expect(groups.loadState == .unreadable)
        #expect(groups.readableSnapshot == nil)
        #expect(MenuBarControlSession.savedLayoutIdentifiers(in: profiles, groups: groups.readableSnapshot) == nil)
        // What passing the in-memory set did: an empty reference set, under which both snapshots expire.
        let inMemory = try #require(MenuBarControlSession.savedLayoutIdentifiers(in: profiles, groups: groups.groupSet))
        #expect(inMemory.isEmpty)
        #expect(Self.expired(given: inMemory) == [Self.member, Self.other], "the data loss the nil prevents")
    }

    @Test("A profile list that failed to load, with profile files beside it, is no reference set")
    func failedManifestLoadSkipsThePrune() throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // A profile file and no list: ProfileManager holds no profiles, the list reads as no list yet, and the two agree on
        // "none". Only the load error says the profiles weren't read.
        try Data("{}".utf8).write(to: directory.appending(path: "\(UUID().uuidString).json"))
        let profiles = ProfileManager(profilesDirectory: directory)

        #expect(profiles.manifestLoadError != nil)
        #expect(MenuBarControlSession.listedProfileIDs(manifest: profiles.manifestURL) == [])
        #expect(profiles.profiles.isEmpty)
        #expect(MenuBarControlSession.savedLayoutIdentifiers(in: profiles, groups: .empty) == nil)
    }

    @Test("A list that can't be decoded is no reference set")
    func corruptManifestSkipsThePrune() throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("not json".utf8).write(to: directory.appending(path: "profiles.json"))
        let profiles = ProfileManager(profilesDirectory: directory)

        #expect(MenuBarControlSession.savedLayoutIdentifiers(in: profiles, groups: .empty) == nil)
    }

    @Test("Readable groups and profiles still prune: a member the groups name is kept, an unnamed one expires")
    func readableReferencesStillPrune() throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let groups = MenuBarItemGroupManager()
        groups.apply(MenuBarItemGroupSet(groups: [MenuBarItemGroup(name: "Folder", memberIdentifiers: [Self.member, "com.example.a:A"])]))
        let profiles = ProfileManager(profilesDirectory: directory)

        #expect(groups.readableSnapshot != nil)
        #expect(profiles.manifestLoadError == nil)
        let saved = try #require(MenuBarControlSession.savedLayoutIdentifiers(in: profiles, groups: groups.readableSnapshot))
        #expect(saved.contains(SectionLayoutRecord.key(Self.member)))
        #expect(Self.expired(given: saved) == [Self.other], "only the snapshot nothing names expires")
    }

    @Test("A skipped prune is logged once a launch and leaves the prune to try again")
    func skippedPruneIsNotedOnce() throws {
        let (mechanism, directory) = try makeMechanism()
        defer { try? FileManager.default.removeItem(at: directory) }
        let controller = RebrabSectionController(context: nil, hider: mechanism, defaults: Defaults.store, ownBundleIDs: [])
        controller.pruneInputs.savedLayoutIdentifiers = { nil }
        #expect(!controller.prune.skipLogged)

        controller.pruneRetainedSnapshotsNow()
        #expect(controller.prune.skipLogged)
        #expect(!controller.hasPrunedRetained, "the next look tries again")
        controller.pruneRetainedSnapshotsNow()
        #expect(controller.prune.skipLogged)
        #expect(!controller.hasPrunedRetained)

        controller.pruneInputs.savedLayoutIdentifiers = { [] }
        controller.pruneRetainedSnapshotsNow()
        #expect(controller.hasPrunedRetained, "readable references let it run")
    }

    @Test("The started session's prune input is nil with an unreadable group store, and names the groups' members with a readable one")
    func sessionWiring() throws {
        let unreadableProfiles = try scratchDirectory()
        let readableProfiles = try scratchDirectory()
        defer {
            try? FileManager.default.removeItem(at: unreadableProfiles)
            try? FileManager.default.removeItem(at: readableProfiles)
        }
        // A throwaway profile folder for each app state, so the profile list is readable and only the groups can make the input nil.
        Defaults.set(Data("broken".utf8), forKey: .menuBarItemGroups)
        let unreadable = ProfileManager.$directoryOverride.withValue(unreadableProfiles) { AppState() }
        #expect(unreadable.itemGroupManager.loadState == .unreadable)
        #expect(unreadable.itemGroupManager.groupSet == .empty)
        try withStartedSession(unreadable) { input in
            #expect(input() == nil, "the in-memory empty set is not a reference set")
        }

        Defaults.removeObject(forKey: .menuBarItemGroups)
        let readable = ProfileManager.$directoryOverride.withValue(readableProfiles) { AppState() }
        readable.itemGroupManager.apply(MenuBarItemGroupSet(groups: [MenuBarItemGroup(name: "Folder", memberIdentifiers: [Self.member, "com.example.a:A"])]))
        try withStartedSession(readable) { input in
            #expect(input()?.contains(SectionLayoutRecord.key(Self.member)) == true)
        }
    }

    /// #478 N2: a Set Aside's none protects profiles' groups by withholding readableSnapshot, but the prune saves nothing over a
    /// profile, so it runs, keeping what a saved profile's groups name.
    @Test("While a Set Aside's none protects profiles' groups, the started session's prune still runs and keeps a profile's group member")
    func protectedGroupsStillPrune() throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var content = Bartender7ProfileTemplate.defaultBase
        content.menuBarLayout.itemGroups = MenuBarItemGroupSet(groups: [MenuBarItemGroup(name: "Kept", memberIdentifiers: [Self.member, "com.example.a:A"])])
        _ = try ProfileManager(profilesDirectory: directory).saveProfile(name: "Profile", content: content)
        // No groups stored and the marker a Set Aside that left none writes.
        Defaults.store.set(true, forKey: GroupsSetAsideProtection.key)
        let appState = ProfileManager.$directoryOverride.withValue(directory) { AppState() }
        try #require(appState.itemGroupManager.loadState != .unreadable)
        try #require(appState.itemGroupManager.readableSnapshot == nil, "the protection is on")
        try withStartedSession(appState) { input in
            let saved = try #require(input(), "the prune runs")
            #expect(saved.contains(SectionLayoutRecord.key(Self.member)))
            #expect(Self.expired(given: saved) == [Self.other], "the profile's group member is kept; only what nothing names expires")
        }
    }

    private func makeMechanism() throws -> (MenuBarMechanism, URL) {
        let directory = try scratchDirectory()
        let control = MenuBarController(
            stateDirectory: directory, preferences: InMemoryPreferences(), home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), requiresGrants: false
        )
        return (MenuBarMechanism(testing: control, modeDefaults: suites.store()), directory)
    }

    /// Starts a session on this app state, as the app does, and hands over the prune input it installed on the controller.
    private func withStartedSession(_ appState: AppState, _ body: (@MainActor () -> Set<String>?) throws -> Void) throws {
        let (mechanism, directory) = try makeMechanism()
        defer { try? FileManager.default.removeItem(at: directory) }
        let controller = RebrabSectionController(context: nil, hider: mechanism, defaults: Defaults.store, ownBundleIDs: [])
        let session = MenuBarControlSession(mechanism: mechanism)
        session.start(controller: controller, appState: appState)
        defer { session.stopResilience() }
        try body { controller.pruneInputs.savedLayoutIdentifiers() }
    }
}
