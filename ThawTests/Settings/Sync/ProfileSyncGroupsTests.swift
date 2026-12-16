//
//  ProfileSyncGroupsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

extension ProfileSyncTests {
    @Test("Landing the new profile’s order retains the local folder and its style", .barReadable)
    func preserveLocalFolder() async throws {
        try await withFolder { folder, sync, local in
            let icons = folder.appending(path: "Icons", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: icons, withIntermediateDirectories: false)
            let world = try GroupFolderIcons.$directoryForTesting.withValue(icons) { try FolderRestoreWorld() }
            local.manager.appState = world.appState
            let one = FolderRestoreWorld.item("One", "A")
            let two = FolderRestoreWorld.item("Two", "B")
            world.run([one, two])
            world.place(.visible, one, two)
            let groupID = try world.group([one, two])
            world.folder(groupID, true)
            let style = GroupFolders.Style(symbol: "tray.full")
            world.folders.setStyle(style, for: groupID)
            let order = ["hidden": [one.uniqueIdentifier, two.uniqueIdentifier]]
            let peer = try orderedPeer(from: local, order: order)
            try SyncDirectory(folder).save(peer)
            await sync.perform(.connect(try SyncFolder(folder)))
            let review = try #require(sync.status.review)
            await LayoutBackups.$asked.withValue(LayoutBackups.BackupRequests()) {
                await sync.perform(.receive(review: review, author: peer.author))
            }
            let added = try #require(local.manager.profiles.first { $0.name == "Home" })
            let layout = try local.manager.loadProfile(id: added.id).menuBarLayout
            let itemOrder = try #require(layout.itemOrder)
            #expect(itemOrder == order)
            world.appState.itemManager.commitProfile(
                groups: .land(layout.itemGroups), itemSectionMap: [:], itemOrder: itemOrder, to: world.controller
            )
            await world.settle()
            #expect(world.groups.groupSet.group(id: groupID) != nil)
            #expect(world.isFolder(groupID))
            #expect(world.folders.style(for: groupID) == style)
        }
    }

    @Test("A new profile uses this Mac’s current groups while existing profiles keep their own groups")
    func localGroups() async throws {
        try await withFolder { folder, sync, local in
            let app = AppState()
            local.manager.appState = app
            let id = try #require(local.manager.profiles.first?.id)
            var desk = try local.manager.loadProfile(id: id)
            let saved = groups("Saved")
            desk.menuBarLayout.itemGroups = saved
            try local.manager.replaceProfile(desk)
            let peer = try orderedPeer(from: local)
            try SyncDirectory(folder).save(peer)
            app.itemGroupManager.apply(groups("Stale"))
            await sync.perform(.connect(try SyncFolder(folder)))
            let review = try #require(sync.status.review)
            let current = groups("Private")
            app.itemGroupManager.apply(current)
            await LayoutBackups.$asked.withValue(LayoutBackups.BackupRequests()) {
                await sync.perform(.receive(review: review, author: peer.author))
            }
            let added = try #require(local.manager.profiles.first { $0.name == "Home" })
            #expect(try local.manager.loadProfile(id: added.id).menuBarLayout.itemGroups == current)
            #expect(try local.manager.loadProfile(id: id).menuBarLayout.itemGroups == saved)
            #expect(app.itemGroupManager.groupSet == current)
            let shared = try #require(String(bytes: peer.encoded(), encoding: .utf8))
            #expect(!shared.contains("itemGroups") && !shared.contains("Private"))
        }
    }

    @Test("An explicit removal stays empty and a missing group store seeds an empty set")
    func noLocalGroups() async throws {
        try await withFolder { folder, sync, local in
            let id = try #require(local.manager.profiles.first?.id)
            var desk = try local.manager.loadProfile(id: id)
            desk.menuBarLayout.itemGroups = .empty
            try local.manager.replaceProfile(desk)
            let peer = try orderedPeer(from: local)
            try SyncDirectory(folder).save(peer)
            await sync.perform(.connect(try SyncFolder(folder)))
            let review = try #require(sync.status.review)
            await sync.perform(.receive(review: review, author: peer.author))
            let added = try #require(local.manager.profiles.first { $0.name == "Home" })
            #expect(try local.manager.loadProfile(id: added.id).menuBarLayout.itemGroups == .empty)
            #expect(try local.manager.loadProfile(id: id).menuBarLayout.itemGroups == .empty)
        }
    }

    @Test("Unreadable local groups prevent additions without overriding the previous recovery point")
    func unreadableGroups() async throws {
        try await withFolder { folder, sync, local in
            let before = try local.snapshot()
            let previous = try local.saveRecovery(before).author
            Defaults.set(previous.uuidString, forKey: .profileSyncRecovery)
            Defaults.set(Data([0]), forKey: .menuBarItemGroups)
            sync.start()
            let peer = try orderedPeer(from: local)
            try SyncDirectory(folder).save(peer)
            await sync.perform(.connect(try SyncFolder(folder)))
            let review = try #require(sync.status.review)
            await sync.perform(.receive(review: review, author: peer.author))
            #expect(sync.status.state == .invalid)
            #expect(sync.status.recovery == previous)
            #expect(try local.snapshot() == before)
        }
    }

    private func groups(_ name: String) -> MenuBarItemGroupSet {
        MenuBarItemGroupSet(groups: [
            MenuBarItemGroup(name: name, memberIdentifiers: ["com.example:One", "com.example:Two"]),
        ], suppressedAutomaticNamespaces: ["com.example"])
    }

    private func orderedPeer(
        from local: ProfileSyncLocal,
        order: [String: [String]] = ["hidden": ["com.example:One", "com.example:Two"]]
    ) throws -> SyncRevision {
        let id = try #require(local.manager.profiles.first?.id)
        var profile = try local.manager.loadProfile(id: id)
        profile.menuBarLayout.itemGroups = groups("Foreign")
        profile.menuBarLayout.savedSectionOrder = order
        profile.menuBarLayout.itemOrder = order
        let incoming = try remoteSetup(changing: profile, from: local)
        return try SyncRevision.next(author: UUID(), setup: incoming, after: [])
    }
}
