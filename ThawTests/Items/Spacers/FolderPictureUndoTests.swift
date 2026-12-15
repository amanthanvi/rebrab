//
//  FolderPictureUndoTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// #363: a dissolved folder keeps its style, and its picture stays on disk, so the dissolve's undo brings both back. A
/// later prune of another folder would sweep that picture (`forgetStyles(keeping:)`), but nothing prunes a folder while
/// such an undo is still on the stack: a profile's groups land only when its layout commits (#336), after the apply has
/// cleared the layout undo, and a launch has no undo stack. These pin that, with Opus's repro from the #336/#337 council
/// (F10). F = {A, B} has a picture; H = {X, Y} is another folder.
@MainActor
@Suite("Folder picture through a dissolve's undo", .serialized, .scratchDefaults, .barReadable, .timeLimit(.minutes(1)))
struct FolderPictureUndoTests {
    /// Where an apply's before-apply backups go in these tests (PRF-019).
    static let applyBackups = FileManager.default.temporaryDirectory.appending(path: "FolderPictureUndoTests-backups", directoryHint: .isDirectory)

    private typealias World = FolderRestoreWorld

    private static let alpha = World.item("Alpha", "A")
    private static let bravo = World.item("Bravo", "B")
    private static let xray = World.item("Xray", "X")
    private static let yankee = World.item("Yankee", "Y")

    /// Holds the first wave until opened.
    @MainActor
    final class WaveGate {
        private(set) var calls = 0
        private var waiting: CheckedContinuation<Void, Never>?
        private var isOpen = false

        func run() async -> MenuBarItemSpacingManager.ApplyOutcome {
            calls += 1
            if calls == 1, !isOpen {
                await withCheckedContinuation { waiting = $0 }
            }
            return .init(didRelaunch: false, recoveredBundleIDs: [], failedAppNames: [])
        }

        func open() {
            isOpen = true
            waiting?.resume()
            waiting = nil
        }
    }

    @MainActor
    private struct Setup {
        let world: World
        let manager: ProfileManager
        let folder: UUID
        let other: UUID
        let style: GroupFolders.Style
        let picture: URL
        let directories: [URL]

        var pictureExists: Bool {
            FileManager.default.fileExists(atPath: picture.path)
        }

        /// A profile of the app as it is, with these groups and this item order.
        func profile(groups: MenuBarItemGroupSet, itemOrder: [String: [String]]) throws -> Profile {
            var profile = try manager.loadProfile(id: manager.saveProfile(name: "Work", from: world.appState))
            profile.menuBarLayout.itemGroups = groups
            profile.menuBarLayout.itemOrder = itemOrder
            return profile
        }

        /// The groups as they are, without the other folder's.
        func droppingOther() -> MenuBarItemGroupSet {
            var groups = world.groups.snapshot()
            groups.dissolve(id: other)
            return groups
        }

        func cleanUp() {
            for directory in directories {
                try? FileManager.default.removeItem(at: directory)
            }
        }
    }

    private func setUp() throws -> Setup {
        let icons = FileManager.default.temporaryDirectory.appending(path: "FolderPictureUndo-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: icons, withIntermediateDirectories: true)
        let world = try GroupFolderIcons.$directoryForTesting.withValue(icons) { try World() }
        world.run([Self.alpha, Self.bravo, Self.xray, Self.yankee])
        world.place(.visible, Self.alpha, Self.bravo, Self.xray, Self.yankee)
        let folder = try world.group([Self.alpha, Self.bravo])
        world.folder(folder, true)
        let other = try world.group([Self.xray, Self.yankee])
        world.folder(other, true)
        try #require(world.isFolder(folder) && world.isFolder(other))

        let source = icons.appending(path: "source.png")
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        try #require(rep.representation(using: .png, properties: [:])).write(to: source)
        let name = try GroupFolderIcons.importImage(from: source, into: icons)
        let style = GroupFolders.Style(imageName: name)
        world.folders.setStyle(style, for: folder)
        let picture = try #require(GroupFolderIcons.fileURL(forName: name, in: icons))

        let profiles = try ProfileTestDirectory.make(seeding: [])
        return Setup(
            world: world, manager: ProfileManager(profilesDirectory: profiles), folder: folder, other: other, style: style,
            picture: picture, directories: [icons, profiles]
        )
    }

    /// Ungroup F as Layout and Settings run it, as one undo step.
    private func ungroup(_ setup: Setup) throws {
        let world = setup.world
        world.undoManager.beginUndoGrouping()
        UngroupUndo.ungroup(.user(setup.folder), name: "Duo", manager: world.groups, undoManager: world.undoManager)
        world.undoManager.endUndoGrouping()
        try #require(!world.isFolder(setup.folder))
        try #require(world.undoManager.canUndo)
        try #require(setup.pictureExists, "a dissolve keeps the picture for its undo")
    }

    @Test("Opus's repro: a profile apply that would drop H is cancelled before its lane; the undo brings F back with its picture")
    func cancelledApplyKeepsThePicture() async throws {
        let setup = try setUp()
        defer { setup.cleanUp() }
        let world = setup.world
        try ungroup(setup)
        let profile = try setup.profile(groups: setup.droppingOther(), itemOrder: ["visible": [Self.xray.uniqueIdentifier]])
        let gate = WaveGate()

        let task: Task<ProfileApplyResult, Never> = try ProfileManager.$spacingApplyForTesting.withValue({ await gate.run() }) {
            _ = ProfileApplication.$testInput.withValue(.admitting(backupsIn: Self.applyBackups)) {
                setup.manager.applyProfile(profile, to: world.appState, relaunchesApps: false)
            }
            return try #require(setup.manager.layoutTask)
        }
        await RevealLockFixture.yield { gate.calls >= 1 }
        try #require(gate.calls == 1)
        setup.manager.layoutTask?.cancel()
        gate.open()
        _ = await task.value
        await world.settle()
        #expect(world.isFolder(setup.other), "the cancelled apply landed no groups, so nothing was pruned")
        #expect(setup.pictureExists)
        #expect(world.undoManager.canUndo, "the apply never reached its lane, so the undo survives")

        world.undoManager.undo()
        await world.settle { world.isFolder(setup.folder) }
        #expect(world.isFolder(setup.folder))
        #expect(world.folders.style(for: setup.folder) == setup.style)
        #expect(setup.pictureExists)
    }

    /// #460, N1: a group whose style entry was stored while it wasn't a folder (its folder list set aside, say), turned
    /// into a folder, is this build's folder from then on. Ungroup takes it off the bar and the reconcile that follows
    /// keeps its style for the undo, as for any folder, rather than dropping it with a plain group's.
    @Test("A folder whose style was stored before it became one keeps its picture and unknown fields through Ungroup and Undo")
    func storedStyleFolderSurvivesUngroupUndo() async throws {
        let icons = FileManager.default.temporaryDirectory.appending(path: "FolderPictureUndo-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: icons, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: icons) }
        let picture = UUID().uuidString + ".png"
        try Data([1]).write(to: icons.appending(path: picture))
        let group = MenuBarItemGroup(name: "Duo", memberIdentifiers: [Self.alpha.uniqueIdentifier, Self.bravo.uniqueIdentifier])
        try Defaults.set(JSONEncoder().encode(MenuBarItemGroupSet(groups: [group])), forKey: .menuBarItemGroups)
        Defaults.store.set([group.id.uuidString: ["image": picture, "future": "x"]], forKey: GroupFolders.stylesKey)
        let world = try GroupFolderIcons.$directoryForTesting.withValue(icons) { try World() }
        world.run([Self.alpha, Self.bravo])
        world.place(.visible, Self.alpha, Self.bravo)
        try #require(!world.isFolder(group.id))
        let stored = { Defaults.store.dictionary(forKey: GroupFolders.stylesKey)?[group.id.uuidString] as? [String: Any] }
        let pictureExists = { FileManager.default.fileExists(atPath: icons.appending(path: picture).path) }

        world.folder(group.id, true)
        try #require(world.isFolder(group.id))
        world.undoManager.beginUndoGrouping()
        UngroupUndo.ungroup(.user(group.id), name: "Duo", manager: world.groups, undoManager: world.undoManager)
        world.undoManager.endUndoGrouping()
        try #require(!world.isFolder(group.id))
        try #require(world.groups.groupSet.group(id: group.id) == nil)
        await world.settle()
        #expect(pictureExists(), "the reconcile after the group went keeps the picture for the undo")

        world.undoManager.undo()
        await world.settle { world.isFolder(group.id) }
        #expect(world.isFolder(group.id))
        #expect(stored()?["future"] as? String == "x")
        #expect(stored()?["image"] as? String == picture)
        #expect(pictureExists())
    }

    @Test("An apply that reaches its lane clears the undo before any group lands, so no undone dissolve meets a prune")
    func laneClearsTheUndoFirst() async throws {
        let setup = try setUp()
        defer { setup.cleanUp() }
        let world = setup.world
        try ungroup(setup)
        // No item order: the groups would land here if they dropped no folder. H's do, so nothing lands.
        let profile = try setup.profile(groups: setup.droppingOther(), itemOrder: [:])
        let gate = WaveGate()
        gate.open()

        let task: Task<ProfileApplyResult, Never> = try ProfileManager.$spacingApplyForTesting.withValue({ await gate.run() }) {
            _ = ProfileApplication.$testInput.withValue(.admitting(backupsIn: Self.applyBackups)) {
                setup.manager.applyProfile(profile, to: world.appState, relaunchesApps: false)
            }
            return try #require(setup.manager.layoutTask)
        }
        _ = await task.value
        await world.settle()
        #expect(!world.undoManager.canUndo, "the lane clears the layout undo before either place the groups land")
        #expect(world.isFolder(setup.other))
        #expect(setup.pictureExists)
    }
}
