//
//  ProfileLayoutKeeperTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw
import ThawUI

@MainActor
@Suite("Layout changes are saved into the active profile", .scratchDefaults)
struct ProfileLayoutKeeperTests {
    private struct SaveFailure: Error {}

    /// The settle wait returns at once without suspending, so once a test has
    /// seen a wait asked for, the task that asked has saved or given up.
    private let sleeps = RecordedSleeps()

    private func makeKeeper(
        target: @escaping @MainActor () -> UUID?,
        save: @escaping @MainActor (UUID) throws -> Void
    ) -> ProfileLayoutKeeper {
        ProfileLayoutKeeper(delay: .milliseconds(30), target: target, save: save, sleep: { [sleeps] in try sleeps.sleep(for: $0) })
    }

    @Test func aBurstOfChangesSavesOnce() async {
        let id = UUID()
        var saves = [UUID]()
        let keeper = makeKeeper(target: { id }, save: { saves.append($0) })
        keeper.noteUserLayoutChange()
        keeper.noteUserLayoutChange()
        await sleeps.waitForSleeps(2)
        #expect(sleeps.durations == [.milliseconds(30), .milliseconds(30)])
        #expect(saves == [id])
    }

    @Test func aProfileThatDoesntKeepChangesIsLeftAlone() {
        var saves = [UUID]()
        let keeper = makeKeeper(target: { nil }, save: { saves.append($0) })
        keeper.noteUserLayoutChange()
        // Nothing is scheduled, so no later save can come.
        #expect(sleeps.durations.isEmpty)
        #expect(saves.isEmpty)
    }

    /// The bar then shows the new profile's layout, which isn't the old one's.
    @Test func aSwitchBeforeTheSaveDropsIt() async {
        var active = UUID()
        var saves = [UUID]()
        let keeper = makeKeeper(target: { active }, save: { saves.append($0) })
        keeper.noteUserLayoutChange()
        active = UUID()
        await sleeps.waitForSleeps(1)
        #expect(saves.isEmpty)
    }

    @Test func aFailedSaveIsLoggedNotThrown() async {
        var attempts = 0
        let keeper = makeKeeper(target: { UUID(uuidString: "00000000-0000-0000-0000-000000000001") }, save: { _ in
            attempts += 1
            throw SaveFailure()
        })
        keeper.noteUserLayoutChange()
        await sleeps.waitForSleeps(1)
        #expect(attempts == 1)
    }

    @Test func theAppKeeperSavesNothingWithoutAnActiveProfile() async throws {
        let appState = AppState()
        let keeper = ProfileLayoutKeeper(
            profileManager: appState.profileManager,
            itemManager: appState.itemManager,
            groupManager: appState.itemGroupManager
        )
        // No profile is active in a fresh app state, so nothing is saved.
        keeper.noteUserLayoutChange()
        #expect(appState.profileManager.activeProfileID == nil)
    }

    @Test("Autosave after Reset keeps saved shortcuts and keeps saved groups when the live groups are unreadable",
          .barReadable, arguments: [false, true])
    func autosaveKeepsProfileItemShortcuts(unreadableGroups: Bool) async throws {
        let tmp = try ProfileTestDirectory.make(seeding: [])
        defer { try? FileManager.default.removeItem(at: tmp) }
        let manager = ProfileManager(profilesDirectory: tmp)
        if unreadableGroups { Defaults.set(Data("broken".utf8), forKey: .menuBarItemGroups) }
        let appState = AppState()
        // As after setup: the keeper reads the held-layout state through it, and keeps nothing without it (#474).
        appState.itemManager.appState = appState
        let groups = MenuBarItemGroupSet(groups: [
            MenuBarItemGroup(name: "Saved folder", memberIdentifiers: ["com.example.a:A", "com.example.b:B"]),
        ])
        #expect(appState.itemGroupManager.readableSnapshot == (unreadableGroups ? nil : .empty))
        let key = "com.example:item"
        let combo = KeyCombination(key: .a, modifiers: [.command, .option])
        let shortcuts = [key: try JSONEncoder().encode(combo)]
        HotkeyBindingStore.items.setRawBindings(shortcuts)
        var content = Bartender7ProfileTemplate.defaultBase
        content.menuBarLayout.itemHotkeys = shortcuts
        content.menuBarLayout.itemGroups = groups
        let id = try manager.saveProfile(name: "Work", content: content)
        manager.activeProfileID = id
        let sleeps = sleeps
        let keeper = ProfileLayoutKeeper(
            profileManager: manager,
            itemManager: appState.itemManager,
            groupManager: appState.itemGroupManager,
            sleep: { try sleeps.sleep(for: $0) }
        )

        appState.settings.resetHotkeys()
        keeper.noteUserLayoutChange()
        await sleeps.waitForSleeps(1)

        #expect(HotkeyBindingStore.items.rawBindings().isEmpty)
        let saved = try manager.loadProfile(id: id)
        #expect(saved.menuBarLayout.itemOrder != nil)
        #expect(saved.menuBarLayout.itemHotkeys == shortcuts)
        #expect(saved.menuBarLayout.itemGroups == (unreadableGroups ? groups : .empty))
        withExtendedLifetime((appState, keeper)) {}
    }

    @Test func dragsAndLayoutEditsReportAChange() {
        let repairs = RepairOrchestrator()
        var reports = 0
        repairs.onUserLayoutChange = { reports += 1 }
        repairs.request(.structuralNormalization, cause: .userDragEnded)
        repairs.request(.authoredOrderApply, cause: .userEdit)
        repairs.request(.structuralNormalization, cause: .settled)
        #expect(reports == 2)
    }
}
