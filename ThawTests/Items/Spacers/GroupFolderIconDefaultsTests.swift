//
//  GroupFolderIconDefaultsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// #478 N7: a folder icon's visibility keys go through `Defaults.store`, as the spacers' do, so a test's scratch store
/// takes them and the test host's own defaults never collect them.
@MainActor
@Suite("Folder icon visibility keys", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct GroupFolderIconDefaultsTests {
    private static let alpha = RevealLockListsWorld.item(app: "Alpha", "Alpha")
    private static let beta = RevealLockListsWorld.item(app: "Beta", "Beta")

    @Test(
        "A folder icon writes its visibility keys to the injected store, not the host's standard defaults",
        .enabled(if: DrawingAvailability.isPreviewRun, "without the flag this would put an item on the real bar")
    )
    func visibilityKeysUseTheInjectedStore() throws {
        let lists = try RevealLockListsWorld()
        lists.name([Self.alpha, Self.beta])
        lists.world.seat([Self.alpha, Self.beta], in: .visible)
        lists.assign([:])
        let group = try #require(lists.appState.itemGroupManager.createGroup(name: nil, items: [Self.alpha, Self.beta]))
        let icons = FileManager.default.temporaryDirectory.appending(path: "GroupFolderIconDefaults-\(UUID().uuidString)")
        let folders = GroupFolders(iconDirectory: icons, groupManager: lists.appState.itemGroupManager)
        folders.performSetup(with: lists.appState)
        let name = GroupFolders.autosaveName(for: group.id)
        let keys = ["NSStatusItem Visible \(name)", "NSStatusItem VisibleCC \(name)"]
        try #require(Defaults.store !== UserDefaults.standard, "the scratch store is installed")

        folders.markFolder(group.id, true)
        folders.reconcile()

        try #require(folders.statusItems[group.id] != nil, "the folder's icon was made")
        for key in keys {
            #expect(Defaults.store.bool(forKey: key), "\(key) is in the injected store")
            #expect(UserDefaults.standard.object(forKey: key) == nil, "\(key) never reaches the host's own defaults")
        }
        folders.markFolder(group.id, false)
        #expect(folders.statusItems[group.id] == nil)
        for key in keys {
            #expect(Defaults.store.object(forKey: key) == nil)
        }
        folders.markFolder(group.id, true)
        #expect(keys.allSatisfy { Defaults.store.bool(forKey: $0) }, "Undo republishes both flags")
        folders.markFolder(group.id, false)
        withExtendedLifetime(folders) {}
    }
}
