//
//  TemporaryPositionTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import MenuBarControl
@testable import MenuBarControlCore

@Suite struct TemporaryPositionTests {
    let fixture = JournaledStoreTests()

    @Test("Only the named key moves, and the original table and journal survive a restart",
          arguments: Placement.allCases)
    func roundTrip(edge: Placement) throws {
        var initial = fixture.baseTable
        initial[fixture.b.rawValue] = .real(260.5)
        let (preferences, store, directory) = fixture.makeStores(initial)
        defer { try? FileManager.default.removeItem(at: directory) }
        let initialJournal = try store.journal.load()
        let move = try #require(TemporaryPosition(key: fixture.b, edge: edge, table: store.read()))
        let opened = try store.present(.open(move))
        #expect(opened.changes == [move.move])
        let movable = opened.readBack.leftToRight.filter { !$0.key.isPinned }
        #expect((edge == .before ? movable.first : movable.last)?.key == fixture.b)
        let restarted = PositionTableStore(preferences: preferences, container: fixture.container, journal: store.journal)
        let pending = try #require(restarted.journal.load().pendingPosition)
        let closed = try restarted.present(.close(pending))
        #expect(closed.readBack.raw == initial)
        #expect(try restarted.journal.load() == initialJournal)
        #expect(preferences.writeCount == 2)
    }

    @Test("A changed table, untrusted writer or overlapping placement refuses without a second write")
    func refusal() throws {
        let (preferences, store, directory) = fixture.makeStores()
        defer { try? FileManager.default.removeItem(at: directory) }
        let move = try #require(TemporaryPosition(key: fixture.b, edge: .after, table: store.read()))
        #expect(throws: (any Error).self) {
            try store.present(.open(move), authorizeBeforeWrite: { throw WriteError.unauthorized("test") })
        }
        var changed = fixture.baseTable
        changed[fixture.b.rawValue] = .real(275)
        preferences.externalWrite(.dictionary(changed), forKey: PositionTable.preferenceKey, in: fixture.container)
        #expect(throws: (any Error).self) { try store.present(.open(move)) }
        #expect(try store.journal.load().pendingPosition == nil)
        preferences.externalWrite(.dictionary(fixture.baseTable), forKey: PositionTable.preferenceKey, in: fixture.container)
        _ = try store.present(.open(move))
        let second = try #require(TemporaryPosition(key: fixture.a, edge: .before, table: store.read()))
        #expect(throws: (any Error).self) { try store.present(.open(second)) }
        #expect(throws: (any Error).self) {
            try store.present(.close(move), authorizeBeforeWrite: { throw WriteError.unauthorized("test") })
        }
        #expect(try store.journal.load().pendingPosition == move)
        #expect(preferences.writeCount == 1)
    }

    @Test("New keys, another app’s drag, renamed ranks, a quit and the item’s own drag survive conceal",
          arguments: ["added", "drag-other", "renumbered", "gone", "drag-target"])
    func interveningEdit(scenario: String) throws {
        let (preferences, store, directory) = fixture.makeStores()
        defer { try? FileManager.default.removeItem(at: directory) }
        let move = try #require(TemporaryPosition(key: fixture.b, edge: .after, table: store.read()))
        var changed = try store.present(.open(move)).readBack.raw
        switch scenario {
        case "added": changed["status:com.example.arriving::New"] = .real(285)
        case "drag-other": changed[fixture.a.rawValue] = .real(380)
        case "renumbered":
            for (i, entry) in try store.read().leftToRight.enumerated() where !entry.key.isPinned {
                changed[entry.key.rawValue] = .real(Double(840 - 50 * i))
            }
        case "gone": changed[fixture.b.rawValue] = nil
        default: changed[fixture.b.rawValue] = .real(330)
        }
        preferences.externalWrite(.dictionary(changed), forKey: PositionTable.preferenceKey, in: fixture.container)
        let result = try store.present(.close(move))
        for (name, value) in changed where name != fixture.b.rawValue { #expect(result.readBack.raw[name] == value) }
        switch scenario {
        case "renumbered": #expect(result.readBack.hasSameRanks(as: PositionTable(raw: fixture.baseTable)))
        case "gone", "drag-target": #expect(result.changes.isEmpty && result.readBack.raw == changed)
        default: #expect(result.readBack[fixture.b] == 260)
        }
        #expect(try store.journal.load().pendingPosition == nil)
    }

    @Test("A later profile or Organize edit owns the item, and a prior journal entry survives")
    func profileApply() throws {
        let (_, store, directory) = fixture.makeStores()
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.write(plan: { try PositionPlanner.move(fixture.a, .before, fixture.b, in: $0) })
        let before = try store.journal.load()
        let first = try #require(TemporaryPosition(key: fixture.a, edge: .before, table: store.read()))
        _ = try store.present(.open(first))
        _ = try store.present(.close(first))
        #expect(try store.journal.load() == before)
        _ = try store.present(.open(first))
        let edit = try store.write(plan: { try PositionPlanner.move(fixture.a, .after, fixture.b, in: $0) })
        #expect(try store.journal.load().pendingPosition == nil)
        #expect(try store.journal.load().table.touched[first.name]?.writes.allSatisfy { $0.placement == nil } == true)
        #expect(throws: (any Error).self) { try store.present(.close(first)) }
        #expect(try store.read() == edit.readBack)
    }

    @Test("A change to just the drawn subset retains the requested edge even across stale hidden distances")
    func drawnRenumber() throws {
        let (preferences, store, directory) = fixture.makeStores()
        defer { try? FileManager.default.removeItem(at: directory) }
        let move = try #require(TemporaryPosition(key: fixture.b, edge: .before, table: store.read(), drawn: [fixture.a]))
        var normalized = try store.present(.open(move)).readBack.raw
        normalized[fixture.b.rawValue] = .real(234.5)
        preferences.externalWrite(.dictionary(normalized), forKey: PositionTable.preferenceKey, in: fixture.container)
        let closed = try store.present(.close(move))
        #expect(closed.readBack.raw == fixture.baseTable)
    }

    @Test("One drawn neighbour and the presented item renumber together", arguments: Placement.allCases)
    func singleDrawnNeighbour(edge: Placement) throws {
        var initial = fixture.baseTable
        initial["status:other::int"] = nil
        let c = ItemKey("status:com.example.c::C")
        let (preferences, store, directory) = fixture.makeStores(initial)
        defer { try? FileManager.default.removeItem(at: directory) }
        let move = try #require(TemporaryPosition(key: fixture.b, edge: edge, table: store.read(), drawn: [fixture.a, c]))
        var normalized = try store.present(.open(move)).readBack.raw
        if edge == .after {
            normalized[fixture.a.rawValue] = .real(280)
            normalized[fixture.b.rawValue] = .real(220)
        } else {
            normalized[c.rawValue] = .real(240)
            normalized[fixture.b.rawValue] = .real(300)
        }
        preferences.externalWrite(.dictionary(normalized), forKey: PositionTable.preferenceKey, in: fixture.container)
        let pending = try #require(store.journal.load().pendingPosition)
        let closed = try store.present(.close(pending))
        #expect(closed.readBack.hasSameRanks(as: PositionTable(raw: initial)))
        #expect(closed.changes.map(\.key) == [fixture.b])
        for (name, value) in normalized where name != fixture.b.rawValue { #expect(closed.readBack.raw[name] == value) }
        #expect(try store.journal.load().pendingPosition == nil)
    }

    @Test("Drawn normalization can cross stale distances and newly arrived items")
    func renumberAcrossHiddenKey() throws {
        var initial = fixture.baseTable
        let stale = "status:com.example.hidden::Hidden"
        initial[stale] = .real(250)
        let c = ItemKey("status:com.example.c::C")
        let (preferences, store, directory) = fixture.makeStores(initial)
        defer { try? FileManager.default.removeItem(at: directory) }
        let move = try #require(TemporaryPosition(key: fixture.b, edge: .after, table: store.read(), drawn: [fixture.a, c]))
        var normalized = try store.present(.open(move)).readBack.raw
        normalized[fixture.a.rawValue] = .real(280)
        normalized[fixture.b.rawValue] = .real(220)
        normalized["status:com.example.arriving::New"] = .real(300)
        preferences.externalWrite(.dictionary(normalized), forKey: PositionTable.preferenceKey, in: fixture.container)
        let closed = try store.present(.close(move))
        let value = try #require(closed.readBack[fixture.b])
        #expect(280 < value && value < 320)
        for (name, value) in normalized where name != fixture.b.rawValue { #expect(closed.readBack.raw[name] == value) }
        #expect(try store.journal.load().pendingPosition == nil)
    }

    @Test("One unrelated drag alone still wins, even with an unchanged integer distance elsewhere")
    func oneUnrelatedDrag() throws {
        let (preferences, store, directory) = fixture.makeStores()
        defer { try? FileManager.default.removeItem(at: directory) }
        let move = try #require(TemporaryPosition(key: fixture.b, edge: .after, table: store.read()))
        var changed = try store.present(.open(move)).readBack.raw
        changed[fixture.a.rawValue] = .real(280)
        preferences.externalWrite(.dictionary(changed), forKey: PositionTable.preferenceKey, in: fixture.container)
        let closed = try store.present(.close(move))
        changed[fixture.b.rawValue] = .real(260)
        #expect(closed.readBack.raw == changed)
    }

    @Test("A newer journal is required through unrelated saves until close or Restore Original Layout", arguments: [false, true], [false, true])
    func recoveryVersion(fullRestore: Bool, keepAppleHide: Bool) throws {
        let (_, store, directory) = fixture.makeStores()
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = store.journal
        try journal.update { $0.recordTrackedWrite(bundleID: "one.app", previous: true, written: false) }
        #expect(try journal.load().version == 5)
        let move = try #require(TemporaryPosition(key: fixture.b, edge: .before, table: store.read()))
        _ = try store.present(.open(move))
        #expect(try journal.load().version == 6)
        try journal.update { $0.recordTrackedWrite(bundleID: "two.app", previous: true, written: false) }
        let reloaded = try journal.load()
        #expect(reloaded.version == 6)
        #expect(reloaded.pendingPosition == move)
        try journal.update { $0.recordAppleHide(.weather, original: nil) }
        if !keepAppleHide {
            try journal.update { $0.removeAppleHide(.weather) }
            #expect(try journal.load().version == 6)
        }
        if fullRestore {
            _ = try store.restore()
        } else {
            _ = try store.present(.close(move))
        }
        #expect(try journal.load().pendingPosition == nil)
        if keepAppleHide {
            #expect(try journal.load().version == 6)
            try journal.update { $0.removeAppleHide(.weather) }
        }
        #expect(try journal.load().version == 5)
        #expect(try journal.load().perAppHidden == ["one.app", "two.app"])
    }

    @Test("A normalized neighbour cannot authorize moving a target that lost its edge or ties that neighbour", arguments: [280.0, 290.0])
    func changedTarget(value: Double) throws {
        let (preferences, store, directory) = fixture.makeStores()
        defer { try? FileManager.default.removeItem(at: directory) }
        let move = try #require(TemporaryPosition(key: fixture.b, edge: .after, table: store.read(), drawn: [fixture.a]))
        var changed = try store.present(.open(move)).readBack.raw
        changed[fixture.a.rawValue] = .real(280)
        changed[fixture.b.rawValue] = .real(value)
        preferences.externalWrite(.dictionary(changed), forKey: PositionTable.preferenceKey, in: fixture.container)
        let closed = try store.present(.close(move))
        #expect(closed.readBack.raw == changed && closed.changes.isEmpty)
        #expect(preferences.writeCount == 1)
    }

    @Test("A normalized seat with no single-key solution keeps its recovery marker")
    func cannotRespaceOthers() throws {
        let (preferences, store, directory) = fixture.makeStores()
        defer { try? FileManager.default.removeItem(at: directory) }
        let c = ItemKey("status:com.example.c::C")
        let move = try #require(TemporaryPosition(key: fixture.b, edge: .after, table: store.read(), drawn: [fixture.a, c]))
        var changed = try store.present(.open(move)).readBack.raw
        changed[fixture.a.rawValue] = .real(319.5)
        changed[fixture.b.rawValue] = .real(220)
        preferences.externalWrite(.dictionary(changed), forKey: PositionTable.preferenceKey, in: fixture.container)
        #expect(throws: PlanError.self) { try store.present(.close(move)) }
        #expect(try store.read().raw == changed)
        #expect(try store.journal.load().pendingPosition == move)
        #expect(preferences.writeCount == 1)
    }

    @Test("An explicit user drag is respected even if the same distance survived")
    func observedDrag() throws {
        let (preferences, store, directory) = fixture.makeStores()
        defer { try? FileManager.default.removeItem(at: directory) }
        let move = try #require(TemporaryPosition(key: fixture.b, edge: .after, table: store.read()))
        let opened = try store.present(.open(move))
        let result = try store.present(.close(move, movedByUser: true))
        #expect(result.readBack == opened.readBack)
        #expect(try store.journal.load().pendingPosition == nil)
        #expect(preferences.writeCount == 1)
    }

    @Test("Restore Original Layout owns and clears the pending marker")
    func fullRestore() throws {
        let (preferences, store, directory) = fixture.makeStores()
        defer { try? FileManager.default.removeItem(at: directory) }
        let move = try #require(TemporaryPosition(key: fixture.b, edge: .before, table: store.read()))
        _ = try store.present(.open(move))
        _ = try store.restore()
        #expect(try store.read().raw == fixture.baseTable)
        #expect(try store.journal.load().table.isEmpty)
        #expect(throws: (any Error).self) { try store.present(.close(move)) }
        #expect(preferences.writeCount == 2)
    }

    @Test("Unstable, Apple, pinned, or already placed items do not move")
    func protectedItems() {
        for key in [
            ItemKey.clock, .module("WiFi"), .status(location: "com.apple.Example", name: "A"),
            .status(location: "com.example.app", name: "Item-1"), .other("unknown"),
        ] {
            #expect(!TemporaryPosition.canPlace(key))
        }
        let table = PositionTable(raw: fixture.baseTable)
        #expect(TemporaryPosition(key: fixture.a, edge: .after, table: table) == nil)
    }
}
