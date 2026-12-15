//
//  GroupFolderStyleCarryTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// #460, item 3, through the folders: a newer build's style data survives this build's saves, the pictures it names
/// survive the cleanups, an undone Folder off brings it back, and a plain group's entry follows its group.
@MainActor
@Suite("Folder styles carry what this build doesn't use", .serialized, .scratchDefaults)
struct GroupFolderStyleCarryTests {
    private static let foldersKey = "MenuBarItemGroupManager.folderGroups"
    private static let stylesKey = "MenuBarItemGroupManager.folderStyles"

    /// A scratch picture folder, the folders over it, and the app state they're set up with.
    @MainActor
    private final class World {
        let directory: URL
        let appState: AppState
        let folders: GroupFolders

        init(groups: [MenuBarItemGroup], folders ids: [UUID], styles: Any, pictures: [String] = []) throws {
            directory = FileManager.default.temporaryDirectory.appending(path: "GroupFolderStyleCarryTests-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for name in pictures {
                try Data([1]).write(to: directory.appending(path: name))
            }
            try Defaults.set(JSONEncoder().encode(MenuBarItemGroupSet(groups: groups)), forKey: .menuBarItemGroups)
            Defaults.store.set(ids.map(\.uuidString), forKey: GroupFolderStyleCarryTests.foldersKey)
            Defaults.store.set(styles, forKey: GroupFolderStyleCarryTests.stylesKey)
            appState = AppState()
            folders = GroupFolders(iconDirectory: directory)
            folders.performSetup(with: appState)
        }

        deinit {
            try? FileManager.default.removeItem(at: directory)
        }

        func exists(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: directory.appending(path: name).path)
        }

        func stored(_ id: UUID) -> [String: Any]? {
            Defaults.store.dictionary(forKey: GroupFolderStyleCarryTests.stylesKey)?[id.uuidString] as? [String: Any]
        }
    }

    private static func group(_ name: String) -> MenuBarItemGroup {
        MenuBarItemGroup(name: name, memberIdentifiers: ["com.example.\(name):A", "com.example.\(name):B"])
    }

    @Test("A newer build's style field of each property-list type comes back as it was, type included",
          arguments: Array(0 ..< 8))
    func newerStyleFieldsRoundTrip(index: Int) throws {
        try #require(FolderStyleEntriesTests.futureValues.count == 8)
        let value = FolderStyleEntriesTests.futureValues[index]
        let folder = Self.group("folder")
        let file = UUID().uuidString + ".png"
        let world = try World(
            groups: [folder], folders: [folder.id],
            styles: [folder.id.uuidString: ["symbol": "star", "image": file, "future": value] as [String: Any]],
            pictures: [file]
        )

        #expect(world.folders.canWrite)
        var edited = world.folders.style(for: folder.id)
        edited.color = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        world.folders.setStyle(edited, for: folder.id)

        let entry = try #require(world.stored(folder.id))
        #expect(entry["color"] as? String == "#FF0000")
        #expect(entry["symbol"] as? String == "star")
        #expect(entry["image"] as? String == file)
        #expect(FolderStyleEntriesTests.sameValue(entry["future"], value), "\(type(of: value))")
        #expect(world.exists(file))
    }

    @Test("A style store that's damaged in its structure still refuses every edit", arguments: [0, 1, 2])
    func structuralDamageStillRefuses(shape: Int) throws {
        let folder = Self.group("folder")
        let styles: Any = switch shape {
        case 0: "not a dictionary"
        case 1: ["not-a-uuid": ["symbol": "star"], folder.id.uuidString: ["symbol": "bolt"]]
        default: [folder.id.uuidString: "not an entry"]
        }
        let world = try World(groups: [folder], folders: [folder.id], styles: styles)

        world.folders.setStyle(.init(symbol: "leaf"), for: folder.id)

        #expect(!world.folders.canWrite)
        #expect(world.folders.unreadableStores == [.styles])
        #expect((Defaults.store.object(forKey: Self.stylesKey) as? NSObject) == (styles as? NSObject))
    }

    @Test("A picture named only by a field this build doesn't know survives the launch cleanup")
    func carriedFieldPictureSurvivesSetup() throws {
        let folder = Self.group("folder")
        let dark = UUID().uuidString + ".png", unnamed = UUID().uuidString + ".png"
        let world = try World(
            groups: [folder], folders: [folder.id],
            styles: [folder.id.uuidString: ["symbol": "star", "darkImage": ["light": dark]] as [String: Any]],
            pictures: [dark, unnamed]
        )

        #expect(world.exists(dark))
        #expect(!world.exists(unnamed), "the cleanup ran")
    }

    @Test("Forgetting a gone group's style keeps a picture another stored style still names")
    func forgottenStyleKeepsAPictureStillNamed() throws {
        let kept = Self.group("kept"), gone = Self.group("gone")
        let shared = UUID().uuidString + ".png", own = UUID().uuidString + ".png"
        let world = try World(
            groups: [kept, gone], folders: [kept.id, gone.id],
            styles: [
                kept.id.uuidString: ["symbol": "star", "darkImage": shared] as [String: Any],
                gone.id.uuidString: ["image": shared, "future": own] as [String: Any],
            ],
            pictures: [shared, own]
        )

        world.folders.forgetStyles(keeping: [kept.id])

        #expect(world.exists(shared))
        #expect(!world.exists(own), "a picture only the forgotten entry named goes with it")
        #expect(world.stored(gone.id) == nil)
    }

    @Test("Removing a folder's picture keeps the file while a field this build doesn't know still names it")
    func replacedPictureStillNamedIsKept() throws {
        let folder = Self.group("folder")
        let picture = UUID().uuidString + ".png"
        let world = try World(
            groups: [folder], folders: [folder.id],
            styles: [folder.id.uuidString: ["image": picture, "darkImage": picture]],
            pictures: [picture]
        )

        var edited = world.folders.style(for: folder.id)
        edited.imageName = nil
        world.folders.setStyle(edited, for: folder.id)

        #expect(world.stored(folder.id)?["image"] == nil)
        #expect(world.stored(folder.id)?["darkImage"] as? String == picture)
        #expect(world.exists(picture))
    }

    @Test("Undoing a Folder off puts the fields this build doesn't know back")
    func folderOffUndoKeepsCarriedFields() throws {
        let folder = Self.group("folder")
        let world = try World(groups: [folder], folders: [folder.id], styles: [folder.id.uuidString: ["symbol": "star", "future": "x"]])

        world.folders.markFolder(folder.id, false)
        #expect(world.stored(folder.id) == nil, "a folder turned off leaves the store, as before")
        // As the undo does (GroupFolders.reinstate): the folder back, then its style.
        world.folders.restoreFolder(folder.id, priorSections: nil)
        world.folders.setStyle(world.folders.style(for: folder.id), for: folder.id)

        let entry = try #require(world.stored(folder.id))
        #expect(entry["future"] as? String == "x")
        #expect(entry["symbol"] as? String == "star")
    }

    @Test("A plain group's stored style survives a folder's prune while its group exists")
    func foreignEntrySurvivesAFolderPrune() throws {
        let folder = Self.group("folder"), plain = Self.group("plain")
        let world = try World(
            groups: [folder, plain], folders: [folder.id],
            styles: [folder.id.uuidString: ["symbol": "star"], plain.id.uuidString: ["future": 7]] as [String: [String: Any]]
        )

        world.appState.itemGroupManager.apply(MenuBarItemGroupSet(groups: [plain]))
        world.folders.reconcile()

        #expect(!world.folders.isFolder(.user(folder.id)))
        #expect(world.stored(folder.id) == nil)
        #expect(world.stored(plain.id)?["future"] as? Int == 7)
    }

    @Test("A plain group's stored style is written back while its group exists, and goes with it")
    func foreignEntryFollowsItsGroup() throws {
        let folder = Self.group("folder"), plain = Self.group("plain")
        let world = try World(
            groups: [folder, plain], folders: [folder.id],
            styles: [folder.id.uuidString: ["symbol": "star"], plain.id.uuidString: ["future": 7, "symbol": "bolt"]] as [String: [String: Any]]
        )

        world.folders.setStyle(.init(symbol: "leaf"), for: folder.id)
        #expect(world.stored(plain.id)?["future"] as? Int == 7)

        world.appState.itemGroupManager.apply(MenuBarItemGroupSet(groups: [folder]))
        world.folders.reconcile()

        #expect(world.stored(plain.id) == nil)
        #expect(world.stored(folder.id)?["symbol"] as? String == "leaf")
    }
}
