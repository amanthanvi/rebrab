//
//  TemporaryPlacementStoreTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

/// The real admission, repair lane and journal over an in-memory order table.
/// No test posts input, grants a file or talks to the menu bar.
@MainActor
@Suite("Interactive temporary positions", .serialized, .scratchDefaults)
struct TemporaryPlacementStoreTests {
    private let suites = ScratchSuites(prefix: "TemporaryPlacementStoreTests")
    private let key = ItemKey("status:com.example.b::B")

    @MainActor
    private final class Fixture {
        let state = AppState()
        let item = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.b"), title: "B", instanceIndex: 0),
            windowID: 2, ownerPID: 100, sourcePID: AutomaticWriteKeysTests.Bar.pid("b"),
            bounds: CGRect(x: 1090, y: 0, width: 24, height: 24), title: "B", isOnScreen: true
        )
        let controller: RebrabSectionController
        let writer: MechanismPositionStore
        let preferences: InMemoryPreferences
        let directory = FileManager.default.temporaryDirectory.appending(path: "TemporaryPlacementTests-\(UUID())")
        let observation = BarObservation()
        let initial = PositionTable(raw: [
            "module:Clock": .real(0), "module:BentoBox-0": .real(150),
            "status:com.example.a::A": .real(600), "status:com.example.b::B": .real(450),
            "module:WiFi": .real(225),
        ])
        let gate = PressCommitGate()

        init(defaults: UserDefaults) throws {
            let reader = AutomaticWriteKeysTests.Bar()
            preferences = InMemoryPreferences([.menuBar(home: "/nonexistent"): [PositionTable.preferenceKey: initial.plist]])
            let control = MenuBarController(
                stateDirectory: directory, preferences: preferences, home: "/nonexistent",
                lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: reader, requiresGrants: false
            )
            writer = MechanismPositionStore(mechanism: MenuBarMechanism(testing: control, modeDefaults: defaults))
            controller = RebrabSectionController(
                context: nil, hider: NativeOverflowRoundTwoTests.Hider(), defaults: defaults, ownBundleIDs: []
            )
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let snapshot = try reader.snapshot()
            observation.source = { { (snapshot, try? control.table.read()) } }
            state.itemManager.appState = state
            state.menuBarManager.sectionController = controller
            state.itemManager.itemCache[.hidden] = [item]
            controller.setSection(.hidden, identifier: item.uniqueIdentifier)
            state.settings.layout.menuBarArrangementMode = .automatic
            state.settings.thawBar.openHiddenItemsInMenuBar = true
        }

        var authorization: PressAuthorization {
            PressAuthorization(
                gate: gate, capturedSecurityGeneration: 0, capturedZenStarts: 0,
                scope: .item(key: item.canonicalIdentifier, boundGrant: .unprotected), deputy: nil
            )
        }

        var pending: TemporaryPosition? { writer.mechanism.control.journal.peek()?.pendingPosition }

        func place(token: UInt64) async {
            await state.itemManager.placeTemporaryItem(item, controller: controller, token: token, authorization: authorization)
        }

        func run(_ body: () async throws -> Void) async rethrows {
            defer { try? FileManager.default.removeItem(at: directory) }
            try await BarObservation.$shared.withValue(observation) {
                try await MenuBarPositionStoreProvider.$testStore.withValue(writer) {
                    try await HiddenBarGate.$barDrawn.withValue({ true }) { try await body() }
                }
            }
        }
    }

    @Test("The default never writes, and overlapping menus keep the move until the last owner leaves")
    func endOfPresentation() async throws {
        let fixture = try Fixture(defaults: #require(suites.make()))
        try await fixture.run {
            let manager = fixture.state.itemManager
            let controller = fixture.controller
            let id = fixture.item.uniqueIdentifier
            let before = controller.record
            let first = controller.beginTemporaryItemReveal(id)
            await fixture.place(token: first)
            #expect(fixture.preferences.writeCount == 0)
            fixture.state.settings.thawBar.temporaryItemPlacement = .right
            await fixture.place(token: first)
            let pending = try #require(fixture.pending)
            #expect(pending.key == key)
            #expect(fixture.writer.readTable()?[key] == pending.placed)
            let second = controller.beginTemporaryItemReveal(id)
            controller.endTemporaryItemReveal(id, token: first)
            await manager.restoreTemporaryPlacement()
            #expect(fixture.preferences.writeCount == 1)
            controller.endTemporaryItemReveal(id, token: second)
            await manager.restoreTemporaryPlacement()
            #expect(fixture.preferences.writeCount == 2)
            #expect(fixture.pending == nil)
            #expect(fixture.writer.readTable() == fixture.initial)
            #expect(controller.record == before)
        }
    }

    @Test("Denied, expired, stale or out-of-scope placements never reach the table")
    func refusal() async throws {
        let fixture = try Fixture(defaults: #require(suites.make()))
        try await fixture.run {
            let id = fixture.item.uniqueIdentifier
            let token = fixture.controller.beginTemporaryItemReveal(id)
            fixture.state.settings.thawBar.temporaryItemPlacement = .left
            await fixture.place(token: token + 1)
            fixture.state.settings.layout.menuBarArrangementMode = .manual
            await fixture.place(token: token)
            fixture.state.settings.layout.menuBarArrangementMode = .automatic
            await TestingWriteScope.$locations.withValue(["com.example.a"]) { await fixture.place(token: token) }
            await HiddenBarGate.$barDrawn.withValue({ false }) { await fixture.place(token: token) }
            fixture.gate.update { $0.securityGeneration += 1 }
            await fixture.place(token: token)
            let store = PermittedPositionStore(wrapping: fixture.writer)
            let position = try #require(TemporaryPosition(key: key, edge: .before, table: fixture.initial, identifier: id))
            let lane = RepairLane()
            let hold = try #require(await lane.enter(.itemMove, priority: .user))
            let permit = StoreWritePermit(hold)
            let withoutAuthorization = store.present(.open(position), permit: permit)
            #expect(!withoutAuthorization)
            lane.leave(hold)
            fixture.gate.update { $0.securityGeneration = 0 }
            let expired = store.present(.open(position), authorization: fixture.authorization, permit: permit)
            #expect(!expired)
            #expect(fixture.preferences.writeCount == 0)
            #expect(fixture.pending == nil)
            fixture.controller.endTemporaryItemReveal(id, token: token)
        }
    }

    @Test("A pending undo waits through stand-down, Manual and a scope excluding the item")
    func deferredRecovery() async throws {
        let fixture = try Fixture(defaults: #require(suites.make()))
        try await fixture.run {
            let manager = fixture.state.itemManager
            let mechanism = fixture.writer.mechanism
            let id = fixture.item.uniqueIdentifier
            fixture.state.settings.thawBar.temporaryItemPlacement = .left
            let token = fixture.controller.beginTemporaryItemReveal(id)
            await fixture.place(token: token)
            let pending = try #require(fixture.pending)
            fixture.controller.endTemporaryItemReveal(id, token: token)
            mechanism.standDown(because: "fixture")
            await manager.restoreTemporaryPlacement()
            mechanism.resume()
            fixture.state.settings.layout.menuBarArrangementMode = .manual
            await manager.restoreTemporaryPlacement()
            fixture.state.settings.layout.menuBarArrangementMode = .automatic
            await TestingWriteScope.$locations.withValue(["com.example.a"]) { await manager.restoreTemporaryPlacement() }
            #expect(fixture.pending == pending)
            #expect(fixture.preferences.writeCount == 1)
            await HiddenBarGate.$barDrawn.withValue({ false }) { await manager.restoreTemporaryPlacement() }
            #expect(fixture.pending == nil)
            #expect(fixture.writer.readTable() == fixture.initial)
        }
    }
}
