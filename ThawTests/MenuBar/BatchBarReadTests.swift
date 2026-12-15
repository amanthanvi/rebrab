//
//  BatchBarReadTests.swift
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

/// One read of the bar places a whole batch (MechanismPositionStore.barRead): one Accessibility read of the bar and one read of
/// the table, whatever the number of items, and every item is placed from that one bar.
@MainActor
@Suite("A batch is placed from one bar read and one table read")
struct BatchBarReadTests {
    /// The first call reads the bar this Mac draws; any later one reads another display's, where nothing of ours is drawn.
    private final class Reader: BarReading, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var calls = 0
        let first: MenuBarSnapshot
        let later: MenuBarSnapshot

        init(first: MenuBarSnapshot, later: MenuBarSnapshot) {
            self.first = first
            self.later = later
        }

        func snapshot() throws -> MenuBarSnapshot {
            lock.withLock {
                calls += 1
                return calls == 1 ? first : later
            }
        }

        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot { try snapshot() }
    }

    private final class Count: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func increment() { lock.withLock { count += 1 } }
    }

    private func drawn(_ name: String, x: Double, pid: Int32) -> DrawnItem {
        DrawnItem(
            kind: .statusItem, frame: CGRect(x: x, y: 0, width: 24, height: 24), ownerPID: pid,
            bundleID: "com.example.\(name)", bundlePath: "/Applications/\(name).app", executableName: name
        )
    }

    private func item(_ name: String, _ title: String, x: Double, pid: Int32) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.\(name)"), title: title, instanceIndex: 0),
            windowID: CGWindowID(x * 10) + 1, ownerPID: 100, sourcePID: pid,
            bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: title, isOnScreen: true
        )
    }

    @Test("A drift sample reads one version of the order table, even if another writer changes it")
    func driftReadsOnce() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "DriftSample-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bar = MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [])
        let reader = Reader(first: bar, later: bar)
        let container = PreferenceContainer.menuBar(home: "/nonexistent")
        let preferences = InMemoryPreferences([container: [PositionTable.preferenceKey: .dictionary(["module:Clock": .real(1.25)])]])
        let control = MenuBarController(
            stateDirectory: directory, preferences: preferences, home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: reader, requiresGrants: false
        )
        let store = MechanismPositionStore(mechanism: MenuBarMechanism(testing: control))
        let reads = Count()
        preferences.afterRead = { store, key in
            guard key == PositionTable.preferenceKey else { return }
            reads.increment()
            store.externalWrite(.dictionary([:]), forKey: key, in: container)
        }
        #expect(MenuBarControlSession.tableValues(store) == ["module:Clock": 1.25])
        #expect(reads.value == 1)
        #expect(MenuBarControlSession.tableValues(store) == nil)
        #expect(reads.value == 2)
        #expect(reader.calls == 0)
    }

    @Test("One bar read and one table read place an app's Item-N siblings and another app's item, from the first bar, not a later one")
    func oneReadPerBatch() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "BatchBarReadTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = DrawnItem(kind: .systemItem, frame: CGRect(x: 1401.5, y: 0, width: 198.5, height: 24), ownerPID: 1, identifier: "com.apple.menuextra.clock")
        let ours = MenuBarSnapshot(
            agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1600, height: 33),
            items: [drawn("b", x: 1100, pid: 999_031), drawn("b", x: 1130, pid: 999_031), drawn("a", x: 1190, pid: 999_030), clock].enumerated().map { index, item in
                var item = item
                item.childIndex = index
                return item
            }
        )
        let other = MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 1600, y: 0, width: 1600, height: 33), items: [clock])
        let reader = Reader(first: ours, later: other)
        let preferences = InMemoryPreferences([
            .menuBar(home: "/nonexistent"): [PositionTable.preferenceKey: .dictionary([
                "module:Clock": .real(0), "status:com.example.a::A": .real(226),
                "status:com.example.b::Item-0": .real(232), "status:com.example.b::Item-1": .real(234),
            ])],
        ])
        let tableReads = Count()
        preferences.afterRead = { _, key in if key == PositionTable.preferenceKey { tableReads.increment() } }
        let control = MenuBarController(
            stateDirectory: directory, preferences: preferences, home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: reader, requiresGrants: false
        )
        let store = MechanismPositionStore(mechanism: MenuBarMechanism(testing: control))
        let items = [item("b", "Item-1", x: 1100, pid: 999_031), item("b", "Item-0", x: 1130, pid: 999_031), item("a", "A", x: 1190, pid: 999_030)]
        let read = try #require(store.barRead(of: items))
        #expect(reader.calls == 1, "one Accessibility read of the bar")
        #expect(tableReads.value == 1, "one read of the table")
        #expect(items.allSatisfy { read.places[$0.uniqueIdentifier] == .bar }, "placed from the first bar, where all are drawn")
        #expect(read.barFrame == ours.barFrame)
        #expect(store.unnamed.pinned == nil, "and the snapshot isn't left pinned")
    }

    @Test("barRead(of:snapshot:table:) reuses one cached unnamed-item batch without a pre-populated snapshotCache")
    func sharedSnapshotBarReadCachesUnnamedBatch() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "BatchBarReadCache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = DrawnItem(kind: .systemItem, frame: CGRect(x: 1401.5, y: 0, width: 198.5, height: 24), ownerPID: 1, identifier: "com.apple.menuextra.clock")
        let wifi = DrawnItem(kind: .systemItem, frame: CGRect(x: 1373.5, y: 0, width: 28, height: 24), ownerPID: 1, identifier: "com.apple.menuextra.wifi")
        let snapshot = MenuBarSnapshot(
            agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1600, height: 33),
            items: [drawn("b", x: 1325.5, pid: 999_031), drawn("b", x: 1349.5, pid: 999_031), wifi, clock].enumerated().map { index, item in
                var item = item
                item.childIndex = index
                return item
            }
        )
        let table = PositionTable(raw: [
            "module:Clock": .real(0),
            "module:WiFi": .real(198.5),
            "status:com.example.b::Item-0": .real(250.5),
            "status:com.example.b::Item-1": .real(226.5),
        ])
        let reader = Reader(first: snapshot, later: snapshot)
        let control = MenuBarController(
            stateDirectory: directory, preferences: InMemoryPreferences(), home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: reader, requiresGrants: false
        )
        let store = MechanismPositionStore(mechanism: MenuBarMechanism(testing: control))
        store.unnamed.observations["com.example.b"] = UnnamedItems.Observation(ownerPID: 999_131, drawnCount: 2, since: .now)
        let wifiItem = MenuBarItem(
            tag: MenuBarItemTag(namespace: .menuBarAgent, title: "com.apple.menuextra.wifi", instanceIndex: 0),
            windowID: 99, ownerPID: 1, sourcePID: 1,
            bounds: CGRect(x: 1373.5, y: 0, width: 28, height: 24), title: "Wi-Fi", isOnScreen: true
        )
        let items = [item("b", "Item-1", x: 1325.5, pid: 999_031), item("b", "Item-0", x: 1349.5, pid: 999_031), wifiItem]
        let read = store.barRead(of: items, snapshot: snapshot, table: table)
        #expect(reader.calls == 0, "uses the snapshot in hand")
        #expect(items.allSatisfy { read.places[$0.uniqueIdentifier] == .bar })
        #expect(store.unnamed.cache?.snapshot == snapshot)
        #expect(store.unnamed.cache?.table == table)
        // Recomputing for the second sibling would consume the PID change and lose the first refusal.
        #expect(store.unnamed.cache?.mappings["com.example.b"]?.refusal == .renumbered)
        #expect(store.unnamed.pinned == nil)
        #expect(store.unnamed.pinnedAt == nil)
    }

    @Test("BarOverflowSiblingIndex matches BarOverflow.mayBeSibling across normal, tied, and mismatched siblings")
    func siblingIndexMatchesStaticCheck() {
        let clock = DrawnItem(kind: .systemItem, frame: CGRect(x: 1400, y: 0, width: 200, height: 24), ownerPID: 1, identifier: "com.apple.menuextra.clock", childIndex: 0)
        let tied0 = drawn("t", x: 1350, pid: 40)
        var tied1 = drawn("t", x: 1320, pid: 40)
        tied1.childIndex = 2
        var single = drawn("s", x: 1290, pid: 41)
        single.childIndex = 3
        var tied0Indexed = tied0
        tied0Indexed.childIndex = 1
        let snapshot = MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1600, height: 33), items: [clock, tied0Indexed, tied1, single])
        let table = PositionTable(raw: [
            "module:Clock": .real(0),
            "status:com.example.t::Item-0": .real(250),
            "status:com.example.t::Item-1": .real(250),
            "status:com.example.s::Item-0": .real(274),
        ])
        let resolved = ItemResolver.resolve(snapshot, table: table)
        let index = BarOverflowSiblingIndex(resolved: resolved, table: table)
        for entry in resolved.items {
            #expect(index.mayBeSibling(entry) == MechanismPositionStore.BarOverflow.mayBeSibling(entry, in: resolved, table: table))
        }
        #expect(resolved.items.filter { $0.item.ownerPID == 40 }.allSatisfy { index.mayBeSibling($0) })
        #expect(resolved.items.first { $0.item.ownerPID == 41 }.map { !index.mayBeSibling($0) } == true)
    }
}
