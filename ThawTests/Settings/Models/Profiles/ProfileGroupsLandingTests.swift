//
//  ProfileGroupsLandingTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// #336: a profile's groups land in its apply's commit step, with its layout. An apply that doesn't commit (the wave
/// cancelled, a newer apply, a controller that isn't working) changes no group, folder, note, style or picture, and ends
/// its task. With no item order, its groups land only when they drop no folder. F = {A, B}, from Visible, is a folder
/// with a picture, kept in a scratch folder.
@MainActor
@Suite("Profile groups land with the layout's commit", .serialized, .scratchDefaults, .barReadable, .timeLimit(.minutes(1)))
struct ProfileGroupsLandingTests {
    private typealias World = FolderRestoreWorld

    private static let alpha = World.item("Alpha", "A")
    private static let bravo = World.item("Bravo", "B")
    private static let xray = World.item("Xray", "X")
    private static let yankee = World.item("Yankee", "Y")

    /// Holds the first wave until opened; later waves pass at once.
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

    /// The folder's state an apply that doesn't commit must leave as it was.
    @MainActor
    private struct Kept: Equatable {
        let groups: MenuBarItemGroupSet
        let isFolder: Bool
        let notes: FolderPriorSections.Entry?
        let style: GroupFolders.Style
        let pictureExists: Bool
    }

    @MainActor
    private struct Setup {
        let world: World
        let manager: ProfileManager
        let folder: UUID
        let picture: URL
        let directories: [URL]

        func kept() -> Kept {
            Kept(
                groups: world.groups.snapshot(),
                isFolder: world.isFolder(folder),
                notes: world.notes(folder),
                style: world.folders.style(for: folder),
                pictureExists: FileManager.default.fileExists(atPath: picture.path)
            )
        }

        /// A profile of the app as it is, with these groups and this item order.
        func profile(groups: MenuBarItemGroupSet?, itemOrder: [String: [String]]) throws -> Profile {
            var profile = try manager.loadProfile(id: manager.saveProfile(name: "Work", from: world.appState))
            profile.menuBarLayout.itemGroups = groups
            profile.menuBarLayout.itemOrder = itemOrder
            return profile
        }

        func cleanUp() {
            for directory in directories {
                try? FileManager.default.removeItem(at: directory)
            }
        }
    }

    private func setUp() throws -> Setup {
        let icons = FileManager.default.temporaryDirectory.appending(path: "ProfileGroupsLanding-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: icons, withIntermediateDirectories: true)
        // The world's folders keep their pictures here: no other test's set-up sweeps it.
        let world = try GroupFolderIcons.$directoryForTesting.withValue(icons) { try World() }
        world.run([Self.alpha, Self.bravo, Self.xray, Self.yankee])
        world.place(.visible, Self.alpha, Self.bravo)
        world.place(.hidden, Self.xray, Self.yankee)
        let folder = try world.group([Self.alpha, Self.bravo])
        world.folder(folder, true)
        try #require(world.section(Self.alpha) == .hidden)

        let source = icons.appending(path: "source.png")
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        try #require(rep.representation(using: .png, properties: [:])).write(to: source)
        let name = try GroupFolderIcons.importImage(from: source, into: icons)
        world.folders.setStyle(GroupFolders.Style(imageName: name), for: folder)
        let picture = try #require(GroupFolderIcons.fileURL(forName: name, in: icons))

        let profiles = try ProfileTestDirectory.make(seeding: [])
        return Setup(world: world, manager: ProfileManager(profilesDirectory: profiles), folder: folder, picture: picture, directories: [icons, profiles])
    }

    /// Runs an apply with the wave standing in for spacing, and waits for its task.
    /// input nil runs the production preflight and backup, as controllerNotWorking needs (B-3).
    private func apply(_ profile: Profile, _ setup: Setup, gate: WaveGate = WaveGate(), stubbed: Bool = true) async throws {
        let task = ProfileApplication.$testInput.withValue(stubbed ? testInput(setup) : nil) {
            ProfileManager.$spacingApplyForTesting.withValue({ await gate.run() }) {
                setup.manager.applyProfile(profile, to: setup.world.appState, relaunchesApps: false)
            }
        }
        gate.open()
        _ = await task.value
    }

    private func testInput(_ setup: Setup) -> ProfileApplication.TestInput {
        ProfileApplication.TestInput(
            preflight: { setup.world.appState.menuBarManager.sectionController.isOperational ? nil : .controllerUnavailable },
            backupFolder: setup.directories[0],
            verify: { .applied(limits: []) }
        )
    }

    private static let order = ["hidden": [alpha.uniqueIdentifier, bravo.uniqueIdentifier]]

    // MARK: Exits that don't commit

    @Test("The wave cancelled, as a backup restore cancels it: nothing changes, and the apply's task ends")
    func waveCancelled() async throws {
        let setup = try setUp()
        defer { setup.cleanUp() }
        let before = setup.kept()
        let profile = try setup.profile(groups: .empty, itemOrder: Self.order)
        let gate = WaveGate()

        let task = ProfileApplication.$testInput.withValue(testInput(setup)) {
            ProfileManager.$spacingApplyForTesting.withValue({ await gate.run() }) {
                setup.manager.applyProfile(profile, to: setup.world.appState, relaunchesApps: false)
            }
        }
        await RevealLockFixture.yield { gate.calls >= 1 }
        try #require(gate.calls == 1)
        // A restore stops a profile apply still running (LayoutBackups+App applyMeasured).
        setup.manager.layoutTask?.cancel()
        gate.open()
        let result = await task.value

        #expect(!result.fullyApplied)
        #expect(setup.kept() == before)
        #expect(setup.manager.layoutTask == nil, "the cancelled wave's return ends the task")
    }

    @Test("A newer apply supersedes one waiting on its wave: the older one's groups never land")
    func superseded() async throws {
        let setup = try setUp()
        defer { setup.cleanUp() }
        let before = setup.kept()
        let older = try setup.profile(groups: .empty, itemOrder: Self.order)
        let newer = try setup.profile(groups: setup.world.groups.snapshot(), itemOrder: [:])
        let gate = WaveGate()

        try await ProfileApplication.$testInput.withValue(testInput(setup)) {
            try await ProfileManager.$spacingApplyForTesting.withValue({ await gate.run() }) {
                setup.manager.applyProfile(older, to: setup.world.appState, relaunchesApps: false)
                let first = try #require(setup.manager.layoutTask)
                await RevealLockFixture.yield { gate.calls >= 1 }
                setup.manager.applyProfile(newer, to: setup.world.appState, relaunchesApps: false)
                let second = try #require(setup.manager.layoutTask)
                let newerResult = await second.value
                gate.open()
                let olderResult = await first.value
                #expect(newerResult.fullyApplied)
                #expect(!olderResult.fullyApplied)
            }
        }

        #expect(setup.kept() == before)
        #expect(setup.manager.layoutTask == nil)
    }

    @Test("A controller that isn't working writes no layout, so the profile's groups don't land")
    func controllerNotWorking() async throws {
        let setup = try setUp()
        defer { setup.cleanUp() }
        let before = setup.kept()
        let profile = try setup.profile(groups: .empty, itemOrder: Self.order)
        setup.world.appState.menuBarManager.sectionController = InertSectionController()
        defer { setup.world.appState.menuBarManager.sectionController = setup.world.controller }

        // The production preflight (ProfileLayoutPreflight), not a stand-in for it.
        try await apply(profile, setup, stubbed: false)
        #expect(setup.kept() == before)
        #expect(setup.manager.applyCoordinator.notice != nil)
        #expect(setup.manager.layoutTask == nil)
    }

    // MARK: No item order

    @Test("With no item order, groups that drop no folder land")
    func emptyOrderLandsKeepingFolders() async throws {
        let setup = try setUp()
        defer { setup.cleanUp() }
        var groups = setup.world.groups.snapshot()
        _ = groups.createGroup(name: nil, memberIdentifiers: [Self.xray.uniqueIdentifier, Self.yankee.uniqueIdentifier])
        let profile = try setup.profile(groups: groups, itemOrder: [:])

        try await apply(profile, setup)
        #expect(setup.world.groups.snapshot() == groups)
        #expect(setup.world.isFolder(setup.folder))
        #expect(FileManager.default.fileExists(atPath: setup.picture.path))
        #expect(setup.manager.layoutTask == nil)
    }

    @Test("With no item order, groups that would drop a folder don't land at all")
    func emptyOrderDroppingAFolderLandsNothing() async throws {
        let setup = try setUp()
        defer { setup.cleanUp() }
        let before = setup.kept()
        var groups = MenuBarItemGroupSet.empty
        _ = groups.createGroup(name: nil, memberIdentifiers: [Self.xray.uniqueIdentifier, Self.yankee.uniqueIdentifier])
        let profile = try setup.profile(groups: groups, itemOrder: [:])

        try await apply(profile, setup)
        #expect(setup.kept() == before)
        #expect(setup.manager.layoutTask == nil)
    }

    // MARK: The commit, and applies that carry no groups

    @Test("The commit step lands the groups, so a folder they drop goes for good, its picture file deleted")
    func commitDropsTheFolder() async throws {
        let setup = try setUp()
        defer { setup.cleanUp() }
        let world = setup.world

        world.appState.itemManager.commitProfile(groups: .land(.empty), itemSectionMap: [:], itemOrder: Self.order, to: world.controller)
        #expect(world.groups.snapshot() == .empty)
        await world.waitForFolder(setup.folder, false)
        #expect(world.notes(setup.folder) == nil)
        #expect(world.folders.style(for: setup.folder) == GroupFolders.Style())
        #expect(!FileManager.default.fileExists(atPath: setup.picture.path))
        #expect(world.section(Self.alpha) == .hidden, "the profile names every section: nothing is restored")
    }

    @Test("A restore or Rebuild leaves the groups alone, at its commit and with no item order")
    func leaveKeepsTheGroups() async throws {
        let setup = try setUp()
        defer { setup.cleanUp() }
        let world = setup.world
        let groups = world.groups.snapshot()

        world.appState.itemManager.commitProfile(groups: .leave, itemSectionMap: [:], itemOrder: Self.order, to: world.controller)
        _ = await world.appState.itemManager.applyProfileLayout(
            pinnedHidden: [], pinnedAlwaysHidden: [], sectionOrder: [:], itemSectionMap: [:], itemOrder: [:]
        )
        await world.settle()
        #expect(world.groups.snapshot() == groups)
        #expect(world.isFolder(setup.folder))
        #expect(FileManager.default.fileExists(atPath: setup.picture.path))
    }
}
