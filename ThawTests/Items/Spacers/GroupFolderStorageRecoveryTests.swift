//
//  GroupFolderStorageRecoveryTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

@MainActor
@Suite("Folder storage recovery", .serialized, .scratchDefaults)
struct GroupFolderStorageRecoveryTests {
    private static let foldersKey = "MenuBarItemGroupManager.folderGroups"
    private static let stylesKey = "MenuBarItemGroupManager.folderStyles"

    /// Groups saved for id and neighbor, so the reconcile keeps their styles (#460).
    private static func saveGroups(_ groups: [MenuBarItemGroup]) throws {
        try Defaults.set(JSONEncoder().encode(MenuBarItemGroupSet(groups: groups)), forKey: .menuBarItemGroups)
    }

    private static func group(_ name: String) -> MenuBarItemGroup {
        MenuBarItemGroup(name: name, memberIdentifiers: ["com.example.\(name):A", "com.example.\(name):B"])
    }

    @Test("A neighbor's style with a field this build doesn't know is kept, and so are the pictures; an unreadable folder list refuses",
          arguments: [false, true])
    func partialFolderStorePreservesPictures(badFlags: Bool) throws {
        let folder = Self.group("folder"), neighbor = Self.group("neighbor")
        let id = folder.id
        let file = UUID().uuidString + ".png"
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let image = directory.appending(path: file)
        try Data([1]).write(to: image)
        try Self.saveGroups([folder, neighbor])
        let styles: [String: Any] = badFlags
            ? [id.uuidString: ["image": file]]
            : [id.uuidString: ["image": file], neighbor.id.uuidString: ["future": 7]]
        Defaults.store.set(styles, forKey: Self.stylesKey)
        let flags: Any = badFlags ? "not an array" : [id.uuidString]
        Defaults.store.set(flags, forKey: Self.foldersKey)
        let appState = AppState()
        let folders = GroupFolders(iconDirectory: directory)

        folders.performSetup(with: appState)
        #expect(folders.style(for: id).imageName == file)
        var edited = folders.style(for: id)
        edited.symbol = "star"
        folders.setStyle(edited, for: id)

        #expect(FileManager.default.fileExists(atPath: image.path))
        let expected: [String: Any] = badFlags
            ? styles
            : [id.uuidString: ["image": file, "symbol": "star"], neighbor.id.uuidString: ["future": 7]]
        #expect(NSDictionary(dictionary: Defaults.store.dictionary(forKey: Self.stylesKey) ?? [:]) == NSDictionary(dictionary: expected))
        withExtendedLifetime(appState) {}
    }

    @Test("A folder style record with a field this build doesn't know keeps it and its known fields through an edit")
    func mixedStyleRecordKeepsKnownFields() throws {
        let folder = Self.group("folder")
        let id = folder.id
        let file = UUID().uuidString + ".png"
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let image = directory.appending(path: file)
        try Data([1]).write(to: image)
        try Self.saveGroups([folder])
        let styles: [String: Any] = [id.uuidString: ["symbol": "star", "image": file, "future": 7] as [String: Any]]
        Defaults.store.set(styles, forKey: Self.stylesKey)
        Defaults.store.set([id.uuidString], forKey: Self.foldersKey)
        let appState = AppState()
        let folders = GroupFolders(iconDirectory: directory)

        folders.performSetup(with: appState)
        #expect(folders.canWrite, "a field of another type no longer makes the store unreadable")
        #expect(folders.style(for: id).symbol == "star")
        #expect(folders.style(for: id).imageName == file)
        var edited = folders.style(for: id)
        edited.symbol = "circle"
        folders.setStyle(edited, for: id)

        #expect(folders.style(for: id).imageName == file)
        #expect(FileManager.default.fileExists(atPath: image.path))
        let expected: [String: Any] = [id.uuidString: ["symbol": "circle", "image": file, "future": 7] as [String: Any]]
        #expect(NSDictionary(dictionary: Defaults.store.dictionary(forKey: Self.stylesKey) ?? [:]) == NSDictionary(dictionary: expected))
        withExtendedLifetime(appState) {}
    }

    @Test("Two style keys for one folder, in another letter case, refuse edits and keep both entries and their pictures (#478)")
    func duplicateStyleKeysRefuseEdits() throws {
        let folder = Self.group("folder")
        let id = folder.id
        try Self.saveGroups([folder])
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        // Each entry names a picture of its own: whichever entry a collapse dropped, launch's sweep would delete its picture.
        let pictures = [UUID().uuidString + ".png", UUID().uuidString + ".png"]
        for picture in pictures { try Data([1]).write(to: directory.appending(path: picture)) }
        let styles: [String: Any] = [
            id.uuidString: ["symbol": "star", "image": pictures[0]],
            id.uuidString.lowercased(): ["symbol": "bolt", "image": pictures[1], "future": 7],
        ]
        Defaults.store.set(styles, forKey: Self.stylesKey)
        Defaults.store.set([id.uuidString], forKey: Self.foldersKey)
        let appState = AppState()
        let folders = GroupFolders(iconDirectory: directory)
        folders.performSetup(with: appState)

        var edited = folders.style(for: id)
        edited.text = "A"
        folders.setStyle(edited, for: id)

        #expect(!folders.canWrite)
        #expect(NSDictionary(dictionary: Defaults.store.dictionary(forKey: Self.stylesKey) ?? [:]) == NSDictionary(dictionary: styles))
        for picture in pictures {
            #expect(FileManager.default.fileExists(atPath: directory.appending(path: picture).path), "launch's sweep keeps \(picture)")
        }
        withExtendedLifetime(appState) {}
    }

    @Test("An unreadable folder note store refuses edits and preserves the original notes", arguments: [false, true])
    func unreadableNotesPreventWrites(wrongContainer: Bool) throws {
        let id = UUID()
        let member = "com.example.a:A"
        let fields: [String: Any] = ["before": "visible", "placed": "hidden", "future": 7]
        let notes: Any = wrongContainer ? "unreadable" : [id.uuidString: [member: fields]]
        Defaults.store.set(notes, forKey: FolderPriorSections.defaultsKey)
        Defaults.store.set([id.uuidString], forKey: Self.foldersKey)
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let appState = AppState()
        let folders = GroupFolders(iconDirectory: directory)
        folders.performSetup(with: appState)

        folders.resavePriorSections()
        folders.markFolder(id, false)

        #expect(!folders.canWrite)
        #expect(folders.isFolder(.user(id)))
        #expect((Defaults.store.object(forKey: FolderPriorSections.defaultsKey) as? NSObject) == (notes as? NSObject))
        if !wrongContainer {
            #expect(folders.priorSectionsEntry(for: id)?[member] == .init(before: .visible, placed: .hidden))
        }
        withExtendedLifetime(appState) {}
    }

    enum Edit: Sendable {
        case changeStyle, importImage, folderOff, folderOn, ungroup, removeMember, reinstate
    }

    @Test("Folder commands refuse before side effects while profile groups are only in memory",
          arguments: [Edit.changeStyle, .importImage, .folderOff, .folderOn, .ungroup, .removeMember, .reinstate])
    func unreadableGroupsRefuseFolderWrites(_ edit: Edit) throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let image = directory.appending(path: UUID().uuidString + ".png")
        try Data([1]).write(to: image)
        let group = MenuBarItemGroup(name: "Folder", memberIdentifiers: ["com.example.a:A", "com.example.b:B"])
        let style = [group.id.uuidString: ["image": image.lastPathComponent]]
        Defaults.set(Data("broken".utf8), forKey: .menuBarItemGroups)
        Defaults.store.set(edit == .folderOn ? [] : [group.id.uuidString], forKey: Self.foldersKey)
        Defaults.store.set(style, forKey: Self.stylesKey)
        var original = FolderPriorSections()
        original.replace(["com.example.b:B": .init(before: .visible, placed: .hidden)], for: group.id)
        original.save()
        let appState = AppState()
        let folders = GroupFolders(iconDirectory: directory)
        folders.performSetup(with: appState)
        let groups = MenuBarItemGroupSet(groups: [group])
        appState.itemGroupManager.apply(groups)

        try exercise(edit, folders: folders, appState: appState, group: group, groups: groups)

        #expect(appState.itemGroupManager.groupSet == groups)
        #expect(FolderPriorSections.load().values == original)
        #expect(folders.isFolder(.user(group.id)) == (edit != .folderOn))
        #expect(Defaults.store.dictionary(forKey: Self.stylesKey) as? [String: [String: String]] == style)
        #expect(FileManager.default.fileExists(atPath: image.path))
    }

    private func exercise(
        _ edit: Edit,
        folders: GroupFolders,
        appState: AppState,
        group: MenuBarItemGroup,
        groups: MenuBarItemGroupSet
    ) throws {
        let origin = MenuBarItemGroupOrigin.user(group.id)
        let target = group.memberIdentifiers[0]
        var outcome: GroupFolders.EditOutcome?
        var declined = false
        switch edit {
        case .changeStyle:
            folders.setStyle(.init(symbol: "star"), for: group.id)
        case .importImage:
            try folders.importImage(from: URL(filePath: "/no-image-for-test"), for: group.id)
        case .folderOn, .folderOff:
            folders.setFolder(edit == .folderOn, for: origin, members: [], declined: { declined = true })
            #expect(declined)
        case .ungroup:
            appState.itemGroupManager.routing({ $0.ungroup(origin) }, completion: { outcome = $0 })
            #expect(outcome == .refused)
        case .removeMember:
            appState.itemGroupManager.routing({ $0.removeMemberIdentifier(target) }, taking: [target], completion: { outcome = $0 })
            #expect(outcome == .refused)
        case .reinstate:
            folders.reinstate([], applying: groups) { outcome = $0 }
            #expect(outcome == .refused)
        }
    }
}
