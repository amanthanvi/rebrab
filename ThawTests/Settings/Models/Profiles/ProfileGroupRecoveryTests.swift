//
//  ProfileGroupRecoveryTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import os
import Testing
@testable import Thaw

/// Settings that note each write's key, in order (#460, N1).
private final nonisolated class WriteOrder: UserDefaults {
    private let log = OSAllocatedUnfairLock<[String]>(initialState: [])

    var writes: [String] {
        log.withLock { $0 }
    }

    override func set(_ value: Any?, forKey defaultName: String) {
        log.withLock { $0.append("set \(defaultName)") }
        super.set(value, forKey: defaultName)
    }

    override func removeObject(forKey defaultName: String) {
        log.withLock { $0.append("remove \(defaultName)") }
        super.removeObject(forKey: defaultName)
    }
}

@MainActor
@Suite("Saving layout with unreadable groups", .serialized, .scratchDefaults, .barReadable)
struct ProfileGroupRecoveryTests {
    private static let backupGroups = MenuBarItemGroupSet(groups: [
        MenuBarItemGroup(name: "Recovered", memberIdentifiers: ["com.example.a:A", "com.example.b:B"]),
    ])

    private func seedProfile(_ manager: ProfileManager) throws -> UUID {
        var content = Bartender7ProfileTemplate.defaultBase
        content.menuBarLayout.itemGroups = Self.backupGroups
        return try manager.saveProfile(name: "Original", content: content)
    }

    @Test("Manual profile and layout saves keep saved groups while the live store is unreadable", arguments: [false, true])
    func manualSaveKeepsGroups(layoutOnly: Bool) throws {
        try ProfileTestDirectory.withManager(seeding: []) { manager, _ in
            let id = try seedProfile(manager)
            Defaults.set(Data("broken".utf8), forKey: .menuBarItemGroups)
            let appState = AppState()
            let transient = MenuBarItemGroupSet(groups: [
                MenuBarItemGroup(name: "Another profile", memberIdentifiers: ["com.example.c:C", "com.example.d:D"]),
            ])
            appState.itemGroupManager.apply(transient)

            try manager.updateProfile(id: id, scope: layoutOnly ? .layoutOnly : .all, appState: appState)

            #expect(try manager.loadProfile(id: id).menuBarLayout.itemGroups == Self.backupGroups)
            #expect(try manager.capturedContent(from: appState).menuBarLayout.itemGroups == nil)
        }
    }

    @Test("The layout autosave keeps the profile's groups even when live groups loaded empty")
    func autosaveKeepsGroups() async throws {
        let tmp = try ProfileTestDirectory.make(seeding: [])
        defer { try? FileManager.default.removeItem(at: tmp) }
        let manager = ProfileManager(profilesDirectory: tmp)
        let id = try seedProfile(manager)
        Defaults.set(Data("broken".utf8), forKey: .menuBarItemGroups)
        let appState = AppState()
        appState.itemManager.appState = appState // As after setup: the keeper keeps nothing without it (#474).
        let sleeps = RecordedSleeps()
        let keeper = ProfileLayoutKeeper(
            profileManager: manager,
            itemManager: appState.itemManager,
            groupManager: appState.itemGroupManager,
            sleep: { try sleeps.sleep(for: $0) }
        )
        manager.activeProfileID = id

        keeper.noteUserLayoutChange()
        await sleeps.waitForSleeps(1)

        let saved = try manager.loadProfile(id: id)
        #expect(saved.menuBarLayout.itemOrder != nil, "autosave captured the current layout")
        #expect(saved.menuBarLayout.itemGroups == Self.backupGroups)
        withExtendedLifetime((keeper, appState)) {}
    }

    private static func item(_ bundle: String) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string(bundle), title: "Item-0", instanceIndex: 0),
            windowID: 10, ownerPID: 100, sourcePID: 200,
            bounds: CGRect(x: 100, y: 0, width: 24, height: 24), title: "Item-0", isOnScreen: true
        )
    }

    /// #460, B1: a profile active at launch but not applied, that keeps layout changes, holds the one readable copy of the
    /// groups a Set Aside replaced with none. A drag after the Set Aside saves the layout into it with its own groups,
    /// until a group edit (or a profile apply) makes the live groups the user's again.
    @Test("After a Set Aside leaves no groups, the layout autosave keeps the profile's groups until a group edit or apply",
          arguments: [false, true])
    func setAsideKeepsProfileGroupsUntilAnEdit(applies: Bool) async throws {
        let tmp = try ProfileTestDirectory.make(seeding: [])
        let icons = FileManager.default.temporaryDirectory.appending(path: "ProfileGroupRecoveryTests-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: tmp)
            try? FileManager.default.removeItem(at: icons)
        }
        let manager = ProfileManager(profilesDirectory: tmp)
        let id = try seedProfile(manager)
        Defaults.set(Data("{\"version\":99,\"groups\":[]}".utf8), forKey: .menuBarItemGroups)
        let appState = AppState()
        appState.itemManager.appState = appState // As after setup: the keeper keeps nothing without it (#474).
        let folders = GroupFolders(iconDirectory: icons, groupManager: appState.itemGroupManager)
        folders.performSetup(with: appState)
        let sleeps = RecordedSleeps()
        let keeper = ProfileLayoutKeeper(
            profileManager: manager,
            itemManager: appState.itemManager,
            groupManager: appState.itemGroupManager,
            sleep: { try sleeps.sleep(for: $0) }
        )
        manager.activeProfileID = id

        try folders.setAsideUnreadable()
        #expect(appState.itemGroupManager.readableSnapshot == nil, "none is no snapshot to save over a profile's groups")
        keeper.noteUserLayoutChange()
        await sleeps.waitForSleeps(1)
        #expect(try manager.loadProfile(id: id).menuBarLayout.itemGroups == Self.backupGroups)

        // An apply or an edit that changes nothing leaves it on (N-R1).
        appState.itemGroupManager.apply(nil)
        appState.itemGroupManager.restore(.empty)
        #expect(appState.itemGroupManager.readableSnapshot == nil, "nothing changed")
        keeper.noteUserLayoutChange()
        await sleeps.waitForSleeps(2)
        #expect(try manager.loadProfile(id: id).menuBarLayout.itemGroups == Self.backupGroups)

        if applies {
            appState.itemGroupManager.apply(MenuBarItemGroupSet(groups: [
                MenuBarItemGroup(name: "Applied", memberIdentifiers: ["com.example.e:E", "com.example.f:F"]),
            ]))
        } else {
            try #require(appState.itemGroupManager.createGroup(name: "New", items: [Self.item("com.example.c"), Self.item("com.example.d")]) != nil)
        }
        let live = appState.itemGroupManager.snapshot()
        #expect(appState.itemGroupManager.readableSnapshot == live, "the groups are the user's again")
        keeper.noteUserLayoutChange()
        await sleeps.waitForSleeps(3)
        #expect(try manager.loadProfile(id: id).menuBarLayout.itemGroups == live)
        withExtendedLifetime((keeper, appState, folders)) {}
    }

    /// #460, B-R1: the protection is saved beside the groups, so a relaunch before any group change keeps it, as the
    /// unreadable store did. The first change ends it for good.
    @Test("After a Set Aside leaves no groups, a relaunch still keeps the profile's groups until a group edit")
    func setAsideProtectionLastsARelaunch() async throws {
        let tmp = try ProfileTestDirectory.make(seeding: [])
        let icons = FileManager.default.temporaryDirectory.appending(path: "ProfileGroupRecoveryTests-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: tmp)
            try? FileManager.default.removeItem(at: icons)
        }
        let manager = ProfileManager(profilesDirectory: tmp)
        let id = try seedProfile(manager)
        Defaults.set(Data("{\"version\":99,\"groups\":[]}".utf8), forKey: .menuBarItemGroups)
        let before = AppState()
        let folders = GroupFolders(iconDirectory: icons, groupManager: before.itemGroupManager)
        folders.performSetup(with: before)
        try folders.setAsideUnreadable()
        try #require(Defaults.store.object(forKey: Defaults.Key.menuBarItemGroups.rawValue) == nil, "none is stored as no key")
        #expect(Defaults.store.bool(forKey: GroupsSetAsideProtection.key))

        // The relaunch: the profile that was active at quit is active again, not applied.
        let appState = AppState()
        appState.itemManager.appState = appState // As after setup: the keeper keeps nothing without it (#474).
        let groups = appState.itemGroupManager
        #expect(groups.readableSnapshot == nil, "still no snapshot to save over a profile's groups")
        let sleeps = RecordedSleeps()
        let keeper = ProfileLayoutKeeper(
            profileManager: manager,
            itemManager: appState.itemManager,
            groupManager: groups,
            sleep: { try sleeps.sleep(for: $0) }
        )
        manager.activeProfileID = id
        keeper.noteUserLayoutChange()
        await sleeps.waitForSleeps(1)
        #expect(try manager.loadProfile(id: id).menuBarLayout.itemGroups == Self.backupGroups)

        try #require(groups.createGroup(name: "New", items: [Self.item("com.example.c"), Self.item("com.example.d")]) != nil)
        #expect(groups.readableSnapshot == groups.snapshot())
        #expect(Defaults.store.object(forKey: GroupsSetAsideProtection.key) == nil, "the first change ends it")
        #expect(MenuBarItemGroupManager().readableSnapshot == groups.snapshot(), "and the next launch reads the groups")
        // A marker left beside stored groups (another build saved them since) protects nothing, and goes at launch.
        Defaults.store.set(true, forKey: GroupsSetAsideProtection.key)
        #expect(MenuBarItemGroupManager().readableSnapshot == groups.snapshot())
        #expect(Defaults.store.object(forKey: GroupsSetAsideProtection.key) == nil)
        withExtendedLifetime((keeper, before, appState, folders)) {}
    }

    /// #460, N1: the first change after a Set Aside saves the groups before it ends the protection, so a crash between the
    /// two writes leaves the protection on, or a marker beside stored groups, which the next launch drops.
    @Test("The first group change saves the groups before it ends the Set Aside's protection")
    func groupsSavedBeforeProtectionEnds() throws {
        let name = ScratchDefaults.name("ProfileGroupRecoveryTests")
        defer { ScratchDefaults.remove(name) }
        let defaults = try #require(WriteOrder(suiteName: name))
        defaults.set(true, forKey: GroupsSetAsideProtection.key)
        let groups = MenuBarItemGroupManager(defaults: defaults)
        try #require(groups.readableSnapshot == nil)

        try #require(groups.createGroup(name: "New", items: [Self.item("com.example.c"), Self.item("com.example.d")]) != nil)

        let saved = try #require(defaults.writes.firstIndex(of: "set \(Defaults.Key.menuBarItemGroups.rawValue)"))
        let ended = try #require(defaults.writes.firstIndex(of: "remove \(GroupsSetAsideProtection.key)"))
        #expect(saved < ended)
    }
}
