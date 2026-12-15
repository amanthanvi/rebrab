//
//  FolderLabelsRevealLockTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Synchronization
import Testing
@testable import Thaw

/// MB-SEC-056, wringer 02#2 (= 06#2): an unnamed folder or group is never called after a member behind a lock, its icon's
/// tooltip, VoiceOver label and saved name follow a relock or a move behind a lock, and the Groups tab says nothing of a
/// screened member's app.
@MainActor
@Suite("Reveal lock: folder and group names", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct FolderLabelsRevealLockTests {
    private static let alpha = RevealLockListsWorld.item(app: "Alpha", "Alpha")
    private static let beta = RevealLockListsWorld.item(app: "Beta", "Beta")

    private func world() throws -> (RevealLockListsWorld, MenuBarItemGroup, GroupFolders) {
        let lists = try RevealLockListsWorld()
        lists.name([Self.alpha, Self.beta])
        lists.world.seat([Self.alpha, Self.beta], in: .visible)
        lists.assign([:])
        let group = try #require(lists.appState.itemGroupManager.createGroup(name: nil, items: [Self.alpha, Self.beta]))
        let icons = FileManager.default.temporaryDirectory.appending(path: "FolderLabelsRevealLock-\(UUID().uuidString)")
        let folders = GroupFolders(iconDirectory: icons, groupManager: lists.appState.itemGroupManager)
        folders.performSetup(with: lists.appState)
        return (lists, group, folders)
    }

    private func savedLabels() -> [String: String]? {
        Defaults.store.dictionary(forKey: GroupFolders.labelsKey) as? [String: String]
    }

    @Test("An unnamed folder and group leave out members behind a lock, and fall back to Folder and a count")
    func unnamedFolderAndGroupNamesLeaveOutLockedMembers() throws {
        let (lists, group, folders) = try world()
        #expect(folders.folderName(for: group) == ListFormatter.localizedString(byJoining: ["Alpha", "Beta"]))
        lists.assign([Self.alpha.uniqueIdentifier: .hidden])
        #expect(folders.folderName(for: group) == "Beta")
        lists.assign([Self.alpha.uniqueIdentifier: .hidden, Self.beta.uniqueIdentifier: .hidden])
        #expect(folders.folderName(for: group) == String(localized: "Folder"))

        let resolved = try #require(lists.appState.itemGroupManager.resolvedGroups(for: [Self.alpha, Self.beta]).first)
        let manager = lists.appState.itemGroupManager
        let owner = manager.displayName(for: resolved, in: [Self.alpha, Self.beta]) { _ in false }
        #expect(owner != String(localized: "\(2) items"), "an open group is called after its app")
        #expect(manager.displayName(for: resolved, in: [Self.alpha, Self.beta]) { _ in true } == String(localized: "\(2) items"))
        withExtendedLifetime(folders) {}
    }

    @Test("A folder icon's tooltip, VoiceOver label and saved name follow a move behind a lock, and an unchanged one isn't written")
    func folderLabelsFollowAScreeningChange() async throws {
        let (lists, group, folders) = try world()
        folders.markFolder(group.id, true)
        folders.reconcile()
        let key = GroupFolders.autosaveName(for: group.id)
        let both = ListFormatter.localizedString(byJoining: ["Alpha", "Beta"])
        let button = try #require(folders.statusItems[group.id]?.button)
        #expect(button.toolTip == both && button.accessibilityLabel() == both && savedLabels()?[key] == both)
        for _ in 0 ..< 20 { await Task.yield() }

        lists.assign([Self.alpha.uniqueIdentifier: .hidden])
        await RevealLockFixture.yield { button.toolTip == "Beta" }
        #expect(button.toolTip == "Beta" && button.accessibilityLabel() == "Beta")
        #expect(savedLabels()?[key] == "Beta", "the name its MenuBarItem reads back")

        let writes = Mutex(0)
        let observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: Defaults.store, queue: nil) { _ in
            writes.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        folders.refreshFolderLabels()
        #expect(writes.withLock { $0 } == 0, "an unchanged label isn't written again")
        withExtendedLifetime(folders) {}
    }

    @Test("The Groups tab says nothing of a screened member's app: no not-running badge")
    func groupsTabHidesNotRunningForScreenedMembers() throws {
        let lists = try RevealLockListsWorld()
        let quit = "com.example.Quit:Quit"
        lists.assign([:])
        #expect(MenuBarLayoutGroupsSection.showsNotRunning(quit, live: false, gate: lists.gate))
        #expect(!MenuBarLayoutGroupsSection.showsNotRunning(quit, live: true, gate: lists.gate))
        lists.assign([quit: .hidden])
        #expect(!MenuBarLayoutGroupsSection.showsNotRunning(quit, live: false, gate: lists.gate), "behind the lock, it isn't said to be quit")
    }
}
