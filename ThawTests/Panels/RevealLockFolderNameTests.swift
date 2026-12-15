//
//  RevealLockFolderNameTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Synchronization
import Testing
@testable import Thaw

/// MB-SEC-056, wringer 02#2 (R489r S1): no reader keeps a folder's label for the session. The Layout list's row, the
/// inspector's header and the icon picker's title name a folder icon from its group as they are drawn, as its tile does,
/// and every reader of the display-name memo reads the saved label fresh. Nothing is drawn and no window is made.
@MainActor
@Suite("Reveal lock: a folder's name in Layout's list, inspector and icon picker", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct RevealLockFolderNameTests {
    private static let alpha = RevealLockListsWorld.item(app: "Alpha", "Alpha")
    private static let beta = RevealLockListsWorld.item(app: "Beta", "Beta")
    private static let both = ListFormatter.localizedString(byJoining: ["Alpha", "Beta"])
    private static let folder = String(localized: "Folder")

    /// Alpha and Beta behind Hidden's lock in an unnamed folder, and the folder's icon in Visible.
    private func world() throws -> (lists: RevealLockListsWorld, folders: GroupFolders, icon: MenuBarItem) {
        let lists = try RevealLockListsWorld()
        lists.name([Self.alpha, Self.beta])
        let group = try #require(lists.appState.itemGroupManager.createGroup(name: nil, items: [Self.alpha, Self.beta]))
        let icon = LayoutEditorWorld.item(MenuBarItemTag(namespace: .thaw, title: GroupFolders.autosaveName(for: group.id), instanceIndex: 0))
        lists.world.seat([Self.alpha, Self.beta, icon], in: .visible)
        lists.assign([Self.alpha.uniqueIdentifier: .hidden, Self.beta.uniqueIdentifier: .hidden])
        let icons = FileManager.default.temporaryDirectory.appending(path: "RevealLockFolderName-\(UUID().uuidString)")
        let folders = GroupFolders(iconDirectory: icons, groupManager: lists.appState.itemGroupManager)
        folders.performSetup(with: lists.appState)
        folders.markFolder(group.id, true)
        folders.reconcile()
        return (lists, folders, icon)
    }

    private func row(_ icon: MenuBarItem, _ lists: RevealLockListsWorld) -> String? {
        LayoutItemList.sections(appState: lists.appState, query: "").flatMap(\.rows).first { $0.id == icon.uniqueIdentifier }?.name
    }

    @Test("The Layout list's row names a folder from its group as it is drawn, and the memo reads its saved label fresh")
    func folderRowAndMemoFollowTheLock() throws {
        MenuBarItemDisplayName.clear()
        let (lists, folders, icon) = try world()
        try #require(row(icon, lists) == Self.folder, "behind the lock, the members aren't named")

        lists.gate.installSectionGrants(lists.gate.grant(), for: [.hidden])
        folders.refreshFolderLabels()
        #expect(row(icon, lists) == Self.both)
        #expect(MenuBarItemDisplayName.displayName(for: icon) == Self.both, "the memo's first read of the label")

        // The grant ends. The app writes the label again a turn later, and the settings process reads it later still.
        lists.gate.relock()
        #expect(row(icon, lists) == Self.folder, "the row doesn't wait for the saved label")
        #expect(GroupFolders.shownName(of: icon, appState: lists.appState) == Self.folder, "nor do the inspector and the picker")
        folders.refreshFolderLabels()
        #expect(row(icon, lists) == Self.folder)
        #expect(MenuBarItemDisplayName.displayName(for: icon) == Self.folder, "no reader keeps the first label it saw")
        withExtendedLifetime(folders) {}
    }

    @Test("The icon picker's title follows a folder's name while the picker is up")
    func pickerTitleFollowsTheFolderName() async throws {
        let (lists, folders, icon) = try world()
        lists.gate.installSectionGrants(lists.gate.grant(), for: [.hidden])
        let titles = Mutex([String]())
        let task = ItemIconPicker.retitle(icon, appState: lists.appState) { title in titles.withLock { $0.append(title) } }
        defer { task.cancel() }
        let open = String(localized: "Icon for \(Self.both)")
        await RevealLockFixture.yield { titles.withLock { $0.last } == open }
        #expect(titles.withLock { $0.last } == open)

        lists.gate.relock()
        let locked = String(localized: "Icon for \(Self.folder)")
        await RevealLockFixture.yield { titles.withLock { $0.last } == locked }
        #expect(titles.withLock { $0.last } == locked, "a relock names the folder again, though its icon isn't screened")
        withExtendedLifetime(folders) {}
    }
}
