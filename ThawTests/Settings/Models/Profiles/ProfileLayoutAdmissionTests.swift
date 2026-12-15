//
//  ProfileLayoutAdmissionTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

@MainActor
@Suite(.scratchDefaults, .barReadable)
struct ProfileLayoutAdmissionTests {
    @Test("Losing admission in the layout lane preserves pins, undo and the previous apply spec")
    func refusalInTheLanePrecedesLayoutMutation() async throws {
        let world = LayoutEditorWorld()
        let appState = world.appState
        let manager = appState.itemManager
        manager.appState = appState
        manager.pinnedHiddenBundleIDs = ["com.example.previous"]
        let undo = appState.layoutUndo
        undo.beginUndoGrouping()
        undo.registerUndo(withTarget: appState) { _ in }
        undo.endUndoGrouping()
        try #require(undo.canUndo)

        var verified = false
        let report = LayoutApplyReport(
            recheckAdmission: { .missingGrant },
            verify: {
                verified = true
                return .applied(limits: [])
            }
        )
        let didRun = await LayoutApplyReport.$current.withValue(report) {
            await manager.applyProfileLayout(
                pinnedHidden: ["com.example.requested"], pinnedAlwaysHidden: [], sectionOrder: [:],
                itemSectionMap: ["com.example.requested:Item": "hidden"],
                itemOrder: ["hidden": ["com.example.requested:Item"]]
            )
        }
        #expect(!didRun && report.profileAdmissionRefusal == .missingGrant)
        #expect(!verified)
        #expect(undo.canUndo)
        #expect(manager.pinnedHiddenBundleIDs == ["com.example.previous"])
        #expect(manager.activeProfileLayout == nil)
    }

    @Test("Pins, groups, arrangement switches and a legacy order require admission even without a modern order list")
    func recognizesArrangementFieldsInAnOtherwiseSettingsOnlyProfile() throws {
        let world = LayoutEditorWorld()
        let appState = world.appState
        let folder = try ProfileTestDirectory.make(seeding: [])
        defer { try? FileManager.default.removeItem(at: folder) }
        let manager = ProfileManager(profilesDirectory: folder)
        let id = try manager.saveProfile(name: "Settings only", from: appState)
        var profile = try manager.loadProfile(id: id)
        profile.menuBarLayout = MenuBarLayoutSnapshot(
            savedSectionOrder: [:], pinnedHiddenBundleIDs: [], pinnedAlwaysHiddenBundleIDs: [], customNames: [:]
        )
        let current = ProfileArrangementRequest.Current(
            pinnedHidden: [], pinnedAlwaysHidden: [], groups: .empty,
            alwaysHiddenEnabled: profile.advancedSettings.enableAlwaysHiddenSection,
            newItemsPlacement: .defaultValue
        )
        #expect(!ProfileArrangementRequest.needsAdmission(profile, current: current))

        var pins = profile
        pins.menuBarLayout.pinnedHiddenBundleIDs = ["com.example.pinned"]
        var groups = profile
        var set = MenuBarItemGroupSet.empty
        _ = set.createGroup(name: nil, memberIdentifiers: ["com.example.a:A", "com.example.b:B"])
        groups.menuBarLayout.itemGroups = set
        var sectionSwitch = profile
        sectionSwitch.advancedSettings.enableAlwaysHiddenSection.toggle()
        var oldOrder = profile
        oldOrder.menuBarLayout.savedSectionOrder = ["visible": ["com.example.a:A"]]

        for arranged in [pins, groups, sectionSwitch, oldOrder] {
            #expect(ProfileArrangementRequest.needsAdmission(arranged, current: current))
        }
    }

    @Test("A legacy profile can turn Always Hidden on, so its arrangement requires admission")
    func legacyAlwaysHiddenRequiresAdmission() throws {
        let world = LayoutEditorWorld()
        let folder = try ProfileTestDirectory.make(seeding: [])
        defer { try? FileManager.default.removeItem(at: folder) }
        let manager = ProfileManager(profilesDirectory: folder)
        let id = try manager.saveProfile(name: "Legacy", from: world.appState)
        var profile = try manager.loadProfile(id: id)
        profile.menuBarLayout = MenuBarLayoutSnapshot(savedSectionOrder: [:], pinnedHiddenBundleIDs: [], pinnedAlwaysHiddenBundleIDs: [], customNames: [:])
        profile.storesAlwaysHiddenSection = false
        profile.advancedSettings.enableAlwaysHiddenSection = true
        let current = ProfileArrangementRequest.Current(
            pinnedHidden: [], pinnedAlwaysHidden: [], groups: .empty, alwaysHiddenEnabled: false, newItemsPlacement: .defaultValue
        )
        #expect(ProfileArrangementRequest.needsAdmission(profile, current: current))
    }

    @Test("A pins-only profile persists its pins before reporting success")
    func pinsOnlyApplyPersistsPins() async {
        let world = LayoutEditorWorld()
        let appState = world.appState
        appState.itemManager.appState = appState
        appState.menuBarManager.sectionController = RecordingSectionController(order: [:])
        let bundleID = "com.example.pinned"
        let ran = await appState.itemManager.applyProfileLayout(
            pinnedHidden: [bundleID], pinnedAlwaysHidden: [], sectionOrder: [:], itemSectionMap: [:], itemOrder: [:]
        )
        #expect(ran)
        appState.itemManager.pinnedHiddenBundleIDs = []
        appState.itemManager.loadPinnedBundleIDs()
        #expect(appState.itemManager.pinnedHiddenBundleIDs == [bundleID])
    }

    @Test("Access denied inside write evidence lapses the grant and preserves its changed keys")
    func accessLapsePreservesWriteEvidence() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "profile-write-evidence-\(UUID())", directoryHint: .isDirectory)
        let control = MenuBarController(
            stateDirectory: directory, preferences: InMemoryPreferences(), home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: EmptyBar(), requiresGrants: false
        )
        let mechanism = MenuBarMechanism(testing: control, modeDefaults: Defaults.store)
        let change = PositionChange(key: .status(location: "com.example.test", name: "Item"), from: 310, to: 320)
        let evidence = WriteErrorEvidence(underlying: PreferenceError.accessDenied(path: "/nonexistent"), planned: [change], possiblyTouched: [change])
        #expect(throws: WriteErrorEvidence.self) {
            try mechanism.withAccess(.table) { throw evidence }
        }
        #expect(mechanism.lapsedGrants.contains(.table))
    }

    @Test("Preflight refuses an unreadable journal without moving or editing it")
    func preflightDoesNotQuarantineTheJournal() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "profile-preflight-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let control = MenuBarController(
            stateDirectory: directory, preferences: InMemoryPreferences(), home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: EmptyBar(), requiresGrants: false
        )
        let corrupt = Data("invalid journal".utf8)
        try corrupt.write(to: control.journal.url)
        let mechanism = MenuBarMechanism(testing: control, modeDefaults: Defaults.store)
        let world = LayoutEditorWorld()
        world.appState.menuBarManager.sectionController = RecordingSectionController(order: [.visible: ["com.example.a:A"]])
        try BarReadGate.$override.withValue(.init(trusted: true, steady: true)) { () throws in
            #expect(ProfileLayoutPreflight.refusal(in: world.appState, mechanism: mechanism) == .journalUnreadable)
            #expect(try Data(contentsOf: control.journal.url) == corrupt)
            #expect(control.journal.pendingQuarantines().isEmpty)
        }
    }

    @Test("The verifier pairs against the observed snapshot and does not reenter the store's AX reader")
    func verifierPairsWithoutSynchronousAX() {
        let directory = FileManager.default.temporaryDirectory.appending(path: "profile-pairing-\(UUID())", directoryHint: .isDirectory)
        let control = MenuBarController(
            stateDirectory: directory, preferences: InMemoryPreferences(), home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: UnexpectedBarRead(), requiresGrants: false
        )
        let store = MechanismPositionStore(mechanism: MenuBarMechanism(testing: control, modeDefaults: Defaults.store))
        let item = LayoutEditorWorld.item(MenuBarItemTag(namespace: .string("com.example.Paired"), title: "Paired"), ownerPID: 0)
        let key = ItemKey.status(location: "com.example.Paired", name: "Paired")
        let table = PositionTable(raw: [key.rawValue: .real(310)])
        let snapshot = MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [])
        let bar = ItemResolver.resolve(snapshot, table: table)
        let keys = ProfileLayoutLiveVerification.pairedKeys(
            for: [item.canonicalIdentifier: item], snapshot: snapshot, table: table, bar: bar, store: store
        )
        #expect(keys[item.canonicalIdentifier] == key)
    }

    private struct UnexpectedBarRead: BarReading {
        func snapshot() throws -> MenuBarSnapshot {
            Issue.record("Pairing should reuse the bounded AX snapshot")
            return MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [])
        }

        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot { try snapshot() }
    }

    private struct EmptyBar: BarReading {
        func snapshot() throws -> MenuBarSnapshot { MenuBarSnapshot(agentPID: 1, barFrame: nil, items: []) }
        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot { try snapshot() }
    }
}
