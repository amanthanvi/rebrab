//
//  GroupFolderSetAsideTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// #460, item 1: unreadable groups or folders are reported, and Set Aside copies all four stores and every picture into a
/// file read back before it saves what this build shows in their place. It changes nothing when the copy fails or it's
/// asked outside the started app, and Reset All Settings never touches these stores.
@MainActor
@Suite("Setting aside unreadable groups and folders", .serialized, .scratchDefaults)
struct GroupFolderSetAsideTests {
    private static let groupsKey = Defaults.Key.menuBarItemGroups.rawValue
    private static let foldersKey = GroupFolders.foldersKey
    private static let stylesKey = GroupFolders.stylesKey
    private static let notesKey = FolderPriorSections.defaultsKey
    private static let keys = [groupsKey, foldersKey, stylesKey, notesKey]

    @MainActor
    private final class World {
        let directory: URL
        let aside: URL
        let appState: AppState
        let folders: GroupFolders

        /// Saves each value under its key as given (nil leaves it out), makes pictures, then sets the folders up.
        init(_ values: [String: Any], pictures: [String] = [], setUp: Bool = true) throws {
            let root = FileManager.default.temporaryDirectory.appending(path: "GroupFolderSetAsideTests-\(UUID().uuidString)")
            directory = root.appending(path: "Icons")
            aside = root.appending(path: "SetAside")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for name in pictures {
                try Data(name.utf8).write(to: directory.appending(path: name))
            }
            for (key, value) in values {
                Defaults.store.set(value, forKey: key)
            }
            appState = AppState()
            // Without setup the folders still know the groups, as AppState's own do: only the app state is missing.
            folders = GroupFolders(iconDirectory: directory, groupManager: appState.itemGroupManager)
            if setUp { folders.performSetup(with: appState) }
        }

        deinit {
            try? FileManager.default.removeItem(at: directory.deletingLastPathComponent())
        }

        func exists(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: directory.appending(path: name).path)
        }

        /// The one record of the copy at url.
        func record(_ url: URL) throws -> [String: Any] {
            let array = try #require(SetAsideCopy.readBack(url) as? [Any])
            return try #require(array.first as? [String: Any])
        }

        func asideFiles() -> [String] {
            (try? FileManager.default.contentsOfDirectory(atPath: aside.path)) ?? []
        }
    }

    private static func group(_ name: String) -> MenuBarItemGroup {
        MenuBarItemGroup(name: name, memberIdentifiers: ["com.example.\(name):A", "com.example.\(name):B"])
    }

    private static func groupsData(_ groups: [MenuBarItemGroup]) throws -> Data {
        try JSONEncoder().encode(MenuBarItemGroupSet(groups: groups))
    }

    /// The four stored values, as objects to compare.
    private static func storedValues() -> [String: NSObject] {
        keys.reduce(into: [:]) { values, key in values[key] = Defaults.store.object(forKey: key) as? NSObject }
    }

    @Test("Each unreadable store is reported, and nothing when all can be read", arguments: Array(0 ..< 7))
    func unreadableStoresAreReported(shape: Int) throws {
        let folder = Self.group("folder")
        var values: [String: Any] = try [Self.groupsKey: Self.groupsData([folder]), Self.foldersKey: [folder.id.uuidString]]
        let expected: [GroupFolders.UnreadablePart]
        switch shape {
        case 0: values[Self.foldersKey] = "not a list"; expected = [.folderList]
        case 1: values[Self.foldersKey] = [folder.id.uuidString, ["id": "x"]] as [Any]; expected = [.folderList]
        case 2: values[Self.stylesKey] = "not a dictionary"; expected = [.folderStyles]
        case 3:
            values[Self.notesKey] = [folder.id.uuidString: ["com.example.a:A": ["before": "visible", "placed": "hidden", "x": 1] as [String: Any]]]
            expected = [.folderNotes]
        case 4: values[Self.groupsKey] = Data("not JSON".utf8); expected = [.groups]
        case 5: values[Self.groupsKey] = Data(#"{"version":999,"groups":[]}"#.utf8); expected = [.groups]
        default: expected = []
        }
        let world = try World(values)

        #expect(world.folders.unreadableParts == expected)
        #expect(world.folders.canWrite == expected.isEmpty)
        #expect(world.folders.groupsSavedByNewerVersion == (shape == 5))
    }

    @Test("Set Aside copies every store and every picture first, then saves what's shown, and edits are saved again")
    func setAsideCopiesBeforeChanging() throws {
        let folder = Self.group("folder"), other = Self.group("other")
        let shown = UUID().uuidString + ".png", named = UUID().uuidString + ".png", unnamed = UUID().uuidString + ".png"
        let original: [String: Any] = try [
            Self.groupsKey: Self.groupsData([folder, other]),
            Self.foldersKey: [folder.id.uuidString, ["id": other.id.uuidString, "kind": "stack"]] as [Any],
            Self.stylesKey: [folder.id.uuidString: ["image": shown], other.id.uuidString: ["image": named]],
            Self.notesKey: [folder.id.uuidString: ["com.example.folder:A": ["before": "visible", "placed": "hidden"]]],
        ]
        let world = try World(original, pictures: [shown, named, unnamed])
        #expect(!world.folders.canWrite)
        let before = Self.storedValues()

        let url = try world.folders.setAsideUnreadable(in: world.aside, now: Date(timeIntervalSinceReferenceDate: 812_000_000.5))

        let record = try world.record(url)
        let copied = try #require(record["defaults"] as? [String: Any])
        #expect(NSDictionary(dictionary: copied) == NSDictionary(dictionary: before))
        let pictures = try #require(record["pictures"] as? [String: Data])
        #expect(pictures == [shown: Data(shown.utf8), named: Data(named.utf8), unnamed: Data(unnamed.utf8)], "every picture Rebrab made (B1)")
        #expect(record["parts"] as? [String] == ["folderList"])
        #expect(world.folders.canWrite)
        #expect(world.folders.unreadableParts.isEmpty)
        #expect(Defaults.store.stringArray(forKey: Self.foldersKey) == [folder.id.uuidString])
        // The other group isn't a folder now; its style is a plain group's, kept while its group is, with its picture.
        #expect((Defaults.store.dictionary(forKey: Self.stylesKey)?[other.id.uuidString] as? [String: String]) == ["image": named])
        let next = GroupFolders(iconDirectory: world.directory)
        next.performSetup(with: world.appState)
        #expect(world.exists(named) && world.exists(shown))
        #expect(world.appState.itemGroupManager.createGroup(
            name: nil,
            items: [Self.item("com.example.new", "A"), Self.item("com.example.new", "B")]
        ) != nil, "a group edit is saved again")
    }

    private static func item(_ bundle: String, _ title: String) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string(bundle), title: title, instanceIndex: 0), windowID: 1, ownerPID: 1, sourcePID: 1,
            bounds: CGRect(x: 100, y: 0, width: 24, height: 24), title: title, isOnScreen: true
        )
    }

    @Test("A copy that can't be written or read back changes nothing", arguments: Array(0 ..< 4))
    func failedCopyChangesNothing(way: Int) throws {
        let folder = Self.group("folder")
        let picture = UUID().uuidString + ".png"
        let world = try World(
            [Self.groupsKey: Self.groupsData([folder]), Self.foldersKey: "not a list", Self.stylesKey: [folder.id.uuidString: ["image": picture]]],
            pictures: [picture]
        )
        let before = Self.storedValues()
        let attempt = {
            _ = try world.folders.setAsideUnreadable(in: world.aside)
        }

        switch way {
        case 0:
            try Data([0]).write(to: world.aside)
            #expect(throws: SetAsideCopy.Failure.writeFailed, performing: attempt)
        case 1, 3:
            #if DEBUG
                // Bytes that aren't a property list, then a binary property list that holds something else (S1).
                let other = try way == 1
                    ? Data("other".utf8)
                    : PropertyListSerialization.data(fromPropertyList: [["format": 1]], format: .binary, options: 0)
                #expect(throws: SetAsideCopy.Failure.readBackFailed) {
                    try SetAsideCopy.$writeForTesting.withValue({ _, url in try other.write(to: url) }, operation: attempt)
                }
                #expect(world.asideFiles().isEmpty, "no copy that wasn't verified is left")
            #endif
        default:
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: world.aside.deletingLastPathComponent().path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: world.aside.deletingLastPathComponent().path) }
            #expect(throws: SetAsideCopy.Failure.writeFailed, performing: attempt)
        }

        #expect(Self.storedValues() == before)
        #expect(!world.folders.canWrite)
        #expect(world.exists(picture))
    }

    @Test("Setting aside unreadable groups takes the folders along: the copy holds them and their pictures")
    func groupSetAsideTakesFoldersAlong() async throws {
        let folder = Self.group("folder")
        let picture = UUID().uuidString + ".png"
        let notes: [String: Any] = [folder.id.uuidString: ["com.example.folder:A": ["before": "visible", "placed": "hidden"]]]
        let world = try World(
            [
                Self.groupsKey: Data("not JSON".utf8),
                Self.foldersKey: [folder.id.uuidString],
                Self.stylesKey: [folder.id.uuidString: ["image": picture]],
                Self.notesKey: notes,
            ],
            pictures: [picture]
        )
        #expect(world.folders.unreadableParts == [.groups])
        let before = Self.storedValues()

        let url = try world.folders.setAsideUnreadable(in: world.aside)

        let record = try world.record(url)
        #expect(NSDictionary(dictionary: record["defaults"] as? [String: Any] ?? [:]) == NSDictionary(dictionary: before))
        #expect((record["pictures"] as? [String: Data])?[picture] == Data(picture.utf8))
        #expect(world.appState.itemGroupManager.loadState == .absent)
        #expect(Defaults.store.object(forKey: Self.groupsKey) == nil)
        // The groups shown are none, so the reconcile that follows drops the folder, its style, notes and picture.
        #expect(!world.folders.isFolder(.user(folder.id)))
        #expect(Defaults.store.stringArray(forKey: Self.foldersKey) == [])
        #expect(!world.exists(picture))
    }

    @Test("With unreadable groups, the groups a profile applied this launch are what's saved after Set Aside")
    func setAsideKeepsWhatIsShown() throws {
        let applied = Self.group("applied")
        let world = try World([Self.groupsKey: Data("not JSON".utf8)])
        world.appState.itemGroupManager.apply(MenuBarItemGroupSet(groups: [applied]))
        #expect(Defaults.store.data(forKey: Self.groupsKey) == Data("not JSON".utf8))

        try world.folders.setAsideUnreadable(in: world.aside)

        let saved = try JSONDecoder().decode(MenuBarItemGroupSet.self, from: #require(Defaults.store.data(forKey: Self.groupsKey)))
        #expect(saved == world.appState.itemGroupManager.groupSet)
        #expect(saved.groups.map(\.id) == [applied.id])
    }

    @Test("A note store that can't be read at all leaves every folder an empty entry, so Folder off moves nothing")
    func unreadableNotesBecomeEmptyEntries() throws {
        let folder = Self.group("folder")
        let world = try World([
            Self.groupsKey: Self.groupsData([folder]), Self.foldersKey: [folder.id.uuidString], Self.notesKey: "not notes",
        ])

        try world.folders.setAsideUnreadable(in: world.aside)

        let entry = FolderPriorSections.load().values.entry(for: folder.id)
        #expect(entry == [:], "present and empty, not absent (a folder made before notes were kept)")
        let moves = FolderPriorSections.restore(
            members: folder.memberIdentifiers, entry: entry, current: { _ in .hidden }, live: ["com.example.folder:A": "com.example.folder"]
        )
        #expect(moves.isEmpty)
    }

    @Test("Set Aside refuses in the Settings process and before setup, and when everything can be read")
    func setAsideRefusesOutsideTheStartedApp() throws {
        let unread = try World([Self.groupsKey: Data("not JSON".utf8)], setUp: false)
        #expect(throws: GroupFolders.SetAsideRefusal.notStarted) { try unread.folders.setAsideUnreadable(in: unread.aside) }
        unread.folders.performSetup(with: unread.appState)
        #if DEBUG
            #expect(throws: GroupFolders.SetAsideRefusal.settingsProcess) {
                try GroupFolders.$settingsProcessForTesting.withValue(true) { try unread.folders.setAsideUnreadable(in: unread.aside) }
            }
        #endif
        #expect(unread.asideFiles().isEmpty)
        #expect(Defaults.store.data(forKey: Self.groupsKey) == Data("not JSON".utf8))
        Defaults.store.removeObject(forKey: Self.groupsKey)
        let readable = try World([:])
        #expect(throws: GroupFolders.SetAsideRefusal.nothingUnreadable) { try readable.folders.setAsideUnreadable(in: readable.aside) }
    }

    @Test("The notice leads with a newer version, says what each part loses, and that the copy isn't put back")
    func noticeWording() {
        let newer = UnreadableLayoutDataNotice.message(groupsUnreadable: true, newer: true)
        #expect(newer.contains("Open that version"))
        #expect(newer.contains("Folder icons aren't on the menu bar"))
        let damaged = UnreadableLayoutDataNotice.message(groupsUnreadable: false, newer: false)
        #expect(!damaged.contains("Open that version"))
        #expect(!damaged.contains("Folder icons"))
        let all = UnreadableLayoutDataNotice.confirmation(parts: GroupFolders.UnreadablePart.allCases, newer: true)
        #expect(all.count == 7)
        #expect(all.contains { $0.contains("replaced with the groups Layout shows now") })
        #expect(all.contains { $0.contains("apply that profile first") }, "a profile's groups are kept by applying it first (B1)")
        #expect(all.contains { $0.contains("won't have these groups either") })
        #expect(all.last?.contains("can't put it back") == true)
        #expect(!UnreadableLayoutDataNotice.confirmation(parts: [.groups], newer: false).contains { $0.contains("either") })
        #expect(!UnreadableLayoutDataNotice.confirmation(parts: [.folderStyles], newer: false).contains { $0.contains("profile") })
        let failed = UnreadableLayoutDataNotice.failure(SetAsideCopy.Failure.readBackFailed)
        #expect(failed.contains("couldn't make a complete copy") && failed.contains("folder picture"))
    }

    @Test("Reset All Settings leaves the groups and folder stores as they are")
    func resetAllSettingsLeavesGroupsAndFolders() throws {
        let folder = Self.group("folder")
        let values: [String: Any] = try [
            Self.groupsKey: Self.groupsData([folder]), Self.foldersKey: "not a list",
            Self.stylesKey: [folder.id.uuidString: ["symbol": "star"]],
            Self.notesKey: [folder.id.uuidString: ["com.example.folder:A": ["before": "visible", "placed": "hidden"]]],
        ]
        for (key, value) in values {
            Defaults.store.set(value, forKey: key)
        }
        // As a Set Aside that left no groups saves it (B-R1): it stays with the groups.
        Defaults.store.set(true, forKey: GroupsSetAsideProtection.key)
        let before = Self.storedValues()
        let suites = ScratchSuites(prefix: "GroupFolderSetAsideTests")
        let zoom = try #require(suites.make())

        try AppSettings().resetAllSettingsToDefaults(zoomDefaults: zoom)

        #expect(Self.storedValues() == before)
        #expect(Defaults.store.bool(forKey: GroupsSetAsideProtection.key))
    }
}
