//
//  DrawnFramesTests.swift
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

/// What the item spotlight reads from MenuBarAgent's bar: the frames of the items the bar read places on it, nil without a read.
@MainActor
@Suite("drawnFrames asks the bar what is drawn on it, and gives nothing without a read or a table")
struct DrawnFramesTests {
    /// A bar with the overflow chevron at x = 100, one app overflowed to its left and one drawn to its right. Counts each read.
    final class CountingBar: BarReading, @unchecked Sendable {
        /// What the bar draws.
        enum Layout {
            /// An overflowed app and a drawn one, either side of the chevron.
            case overflowAndDrawn
            /// The Clock and Wi-Fi, with FocusModes 8 pt wider than the table says, so Wi-Fi's value doesn't match its position.
            case appleItems
            /// The Clock and one app that draws two items, whose Item-N keys have values that aren't the drawn distances.
            case twoItemsOfOneApp
            /// The Clock, an item of app b next to it (198.5), one of app a left of that (222.5), and app a's other item in
            /// the overflow, left of the chevron at x = 100.
            case appWithAnOverflowedItem
        }

        private let lock = NSLock()
        private var count = 0
        private(set) var mainThreadReads = 0
        var fails = false
        var layout = Layout.overflowAndDrawn

        var reads: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }

        func snapshot() throws -> MenuBarSnapshot {
            lock.lock()
            count += 1
            if Thread.isMainThread { mainThreadReads += 1 }
            lock.unlock()
            if fails { throw CocoaError(.fileReadUnknown) }
            switch layout {
            case .overflowAndDrawn: break
            case .appleItems: return Self.snapshot([
                DrawnItem(kind: .systemItem, frame: CGRect(x: 1310, y: 0, width: 24, height: 24), ownerPID: 1, identifier: "com.apple.menuextra.wifi"),
                DrawnItem(kind: .systemItem, frame: CGRect(x: 1350, y: 0, width: 30, height: 24), ownerPID: 1, identifier: "com.apple.menuextra.focusmode"),
                DrawnItem(kind: .systemItem, frame: CGRect(x: 1401.5, y: 0, width: 198.5, height: 24), ownerPID: 1, identifier: "com.apple.menuextra.clock"),
            ])
            case .twoItemsOfOneApp: return Self.snapshot([
                DrawnItem(
                    kind: .statusItem, frame: CGRect(x: 1300, y: 0, width: 24, height: 24), ownerPID: DrawnFramesTests.pid("a"),
                    bundleID: "com.example.a", bundlePath: "/Applications/a.app", executableName: "a"
                ),
                DrawnItem(
                    kind: .statusItem, frame: CGRect(x: 1340, y: 0, width: 24, height: 24), ownerPID: DrawnFramesTests.pid("a"),
                    bundleID: "com.example.a", bundlePath: "/Applications/a.app", executableName: "a"
                ),
                DrawnItem(kind: .systemItem, frame: CGRect(x: 1401.5, y: 0, width: 198.5, height: 24), ownerPID: 1, identifier: "com.apple.menuextra.clock"),
            ])
            case .appWithAnOverflowedItem: return Self.snapshot([
                DrawnItem(
                    kind: .statusItem, frame: CGRect(x: 50, y: 0, width: 24, height: 24), ownerPID: DrawnFramesTests.pid("a"),
                    bundleID: "com.example.a", bundlePath: "/Applications/a.app", executableName: "a"
                ),
                DrawnItem(
                    kind: .overflowIndicator, frame: CGRect(x: 100, y: 0, width: 24, height: 24), ownerPID: 1,
                    identifier: ItemResolver.overflowIndicatorIdentifier
                ),
                DrawnItem(
                    kind: .statusItem, frame: CGRect(x: 1300, y: 0, width: 24, height: 24), ownerPID: DrawnFramesTests.pid("a"),
                    bundleID: "com.example.a", bundlePath: "/Applications/a.app", executableName: "a"
                ),
                DrawnItem(
                    kind: .statusItem, frame: CGRect(x: 1340, y: 0, width: 24, height: 24), ownerPID: DrawnFramesTests.pid("b"),
                    bundleID: "com.example.b", bundlePath: "/Applications/b.app", executableName: "b"
                ),
                DrawnItem(kind: .systemItem, frame: CGRect(x: 1401.5, y: 0, width: 198.5, height: 24), ownerPID: 1, identifier: "com.apple.menuextra.clock"),
            ])
            }
            let overflowed = DrawnItem(
                kind: .statusItem, frame: CGRect(x: 50, y: 0, width: 24, height: 24), ownerPID: DrawnFramesTests.pid("b"),
                bundleID: "com.example.b", bundlePath: "/Applications/b.app", executableName: "b"
            )
            let chevron = DrawnItem(
                kind: .overflowIndicator, frame: CGRect(x: 100, y: 0, width: 24, height: 24), ownerPID: 1,
                identifier: ItemResolver.overflowIndicatorIdentifier
            )
            let drawn = DrawnItem(
                kind: .statusItem, frame: CGRect(x: 500, y: 0, width: 24, height: 24), ownerPID: DrawnFramesTests.pid("a"),
                bundleID: "com.example.a", bundlePath: "/Applications/a.app", executableName: "a"
            )
            let items = [overflowed, chevron, drawn].enumerated().map { index, item -> DrawnItem in
                var item = item
                item.childIndex = index
                return item
            }
            return MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: items)
        }

        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot {
            try snapshot()
        }

        private static func snapshot(_ items: [DrawnItem]) -> MenuBarSnapshot {
            MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: items.enumerated().map { index, item in
                var item = item
                item.childIndex = index
                return item
            })
        }
    }

    nonisolated static func pid(_ name: String) -> Int32 {
        name == "a" ? 999_211 : 999_212
    }

    func item(_ name: String, x: Double) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.\(name)"), title: name.uppercased(), instanceIndex: 0),
            windowID: CGWindowID(x) + 1, ownerPID: 100, sourcePID: Self.pid(name),
            bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: name.uppercased(), isOnScreen: true
        )
    }

    func store(
        _ bar: CountingBar,
        table: [String: Double]? = ["status:com.example.a::A": 100, "status:com.example.b::B": 200],
        grantsTable: Bool = true
    ) -> (MechanismPositionStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "DrawnFramesTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let contents: [PreferenceContainer: [String: PlistValue]] = table.map {
            [.menuBar(home: "/nonexistent"): [PositionTable.preferenceKey: .dictionary($0.mapValues(PlistValue.real))]]
        } ?? [:]
        let preferences = InMemoryPreferences(contents)
        let control = MenuBarController(
            stateDirectory: directory, preferences: preferences, home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: bar, requiresGrants: !grantsTable
        )
        return (MechanismPositionStore(mechanism: MenuBarMechanism(testing: control)), directory)
    }

    @Test("A bar item is kept at the bar read's frame, and an overflowed one is left out")
    func barAndOverflow() async {
        let bar = CountingBar()
        let (store, directory) = store(bar)
        defer { try? FileManager.default.removeItem(at: directory) }
        // The walk's frames are stale: A was seen at 480, B at 900 (on the bar by its frame, but the bar read has it overflowed).
        let a = item("a", x: 480)
        let b = item("b", x: 900)
        let frames = await store.drawnFrames(among: [a, b], peers: [a, b])
        #expect(frames?[a.uniqueIdentifier] == CGRect(x: 500, y: 0, width: 24, height: 24), "the bar read's frame, not the walk's")
        #expect(frames?[b.uniqueIdentifier] == nil, "overflowed by the bar read, whatever the walk says")
        #expect(frames?.count == 1)
    }

    @Test("An Apple item whose value doesn't match its drawn position is still outlined at its drawn frame, found by its AX identifier")
    func appleItemByIdentifier() async {
        let bar = CountingBar()
        bar.layout = .appleItems
        let (store, directory) = store(bar, table: ["module:Clock": 0, "module:FocusModes": 198.5, "module:WiFi": 220.5])
        defer { try? FileManager.default.removeItem(at: directory) }
        let wifi = MenuBarItem(
            tag: MenuBarItemTag(namespace: .menuBarAgent, title: "com.apple.menuextra.wifi", instanceIndex: 0),
            windowID: 9, ownerPID: 1, sourcePID: nil, bounds: CGRect(x: 1312, y: 0, width: 24, height: 24), title: "Wi-Fi", isOnScreen: true
        )
        let frames = await store.drawnFrames(among: [wifi], peers: [wifi])
        #expect(frames?[wifi.uniqueIdentifier] == CGRect(x: 1310, y: 0, width: 24, height: 24))
    }

    @Test("An app that draws two items with two Item-N keys whose values aren't the drawn distances gets no frame for either")
    func twoItemsUncertain() async {
        let bar = CountingBar()
        bar.layout = .twoItemsOfOneApp
        let (store, directory) = store(bar, table: ["module:Clock": 0, "status:com.example.a::Item-0": 100, "status:com.example.a::Item-1": 400])
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.a"), title: "Item-0", instanceIndex: 0),
            windowID: 11, ownerPID: 100, sourcePID: Self.pid("a"), bounds: CGRect(x: 1302, y: 0, width: 24, height: 24), title: "Item-0", isOnScreen: true
        )
        let second = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.a"), title: "Item-1", instanceIndex: 0),
            windowID: 12, ownerPID: 100, sourcePID: Self.pid("a"), bounds: CGRect(x: 1342, y: 0, width: 24, height: 24), title: "Item-1", isOnScreen: true
        )
        let frames = await store.drawnFrames(among: [first, second], peers: [first, second])
        #expect(frames?[first.uniqueIdentifier] == nil)
        #expect(frames?[second.uniqueIdentifier] == nil)
    }

    @Test("A reader that throws gives no read at all, not an empty one")
    func readerThrows() async {
        let bar = CountingBar()
        bar.fails = true
        let (store, directory) = store(bar)
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = item("a", x: 500)
        #expect(await store.drawnFrames(among: [a], peers: [a]) == nil)
    }

    @Test("Without a table read there is no read either: nothing is outlined without the table grant")
    func noTable() async {
        let bar = CountingBar()
        let (store, directory) = store(bar, grantsTable: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = item("a", x: 500)
        #expect(await store.drawnFrames(among: [a], peers: [a]) == nil)
    }

    @Test("One call reads the bar once, off the main thread, however many items are resolved, and each call reads again")
    func oneReadPerCall() async {
        let bar = CountingBar()
        let (store, directory) = store(bar)
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = item("a", x: 500)
        let b = item("b", x: 50)
        for call in 1 ... 4 {
            _ = await store.drawnFrames(among: [a, b], peers: [a, b])
            #expect(bar.reads == call, "one walk per call: the resolution uses the walk just made")
        }
        #expect(bar.mainThreadReads == 0, "the walk runs off the main thread")
    }

    @Test("A key that is certain gives the bar's frame; an app that draws several items without one gives none, and one that draws a single item is found by its process")
    func certainKeys() {
        let a = item("a", x: 480)
        let frameA = CGRect(x: 500, y: 0, width: 24, height: 24)
        let key = ItemKey("status:com.example.a::A")
        var bar = MechanismPositionStore.BarOverflow()
        bar.visibleFrames = [key: frameA]
        bar.drawn = [DrawnItem(kind: .statusItem, frame: frameA, ownerPID: Self.pid("a"))]
        #expect(MechanismPositionStore.drawnFrame(of: a, certainKey: key, on: bar) == frameA)
        // No certain key, one drawn item of the process: that one.
        #expect(MechanismPositionStore.drawnFrame(of: a, certainKey: nil, on: bar) == frameA)
        // No certain key and the app draws two: which one this item is can't be told, so none.
        bar.drawn.append(DrawnItem(kind: .statusItem, frame: CGRect(x: 530, y: 0, width: 24, height: 24), ownerPID: Self.pid("a")))
        #expect(MechanismPositionStore.drawnFrame(of: a, certainKey: nil, on: bar) == nil)
        // A certain key still gives its own frame.
        #expect(MechanismPositionStore.drawnFrame(of: a, certainKey: key, on: bar) == frameA)
    }

    @Test("An app's lone drawn item left of the overflow edge isn't outlined by its process, and one right of it is")
    func loneEntryAndTheEdge() {
        let a = item("a", x: 480)
        var bar = MechanismPositionStore.BarOverflow()
        bar.edge = 124
        bar.drawn = [DrawnItem(kind: .statusItem, frame: CGRect(x: 50, y: 0, width: 24, height: 24), ownerPID: Self.pid("a"))]
        #expect(MechanismPositionStore.drawnFrame(of: a, certainKey: nil, on: bar) == nil, "in the overflow")
        bar.drawn = [DrawnItem(kind: .statusItem, frame: CGRect(x: 500, y: 0, width: 24, height: 24), ownerPID: Self.pid("a"))]
        #expect(MechanismPositionStore.drawnFrame(of: a, certainKey: nil, on: bar) == CGRect(x: 500, y: 0, width: 24, height: 24))
        bar.edge = nil
        #expect(MechanismPositionStore.drawnFrame(of: a, certainKey: nil, on: bar) != nil, "no chevron: nothing is overflowed")
    }

    @Test("A pinned Control Center control is found by its stable identity: the tag title has no instance UUID, the AX identifier keeps it")
    func pinnedControlCenterControl() {
        let darkMode = ":com.apple.controlcenter:com.apple.controls.display:com.apple.controls.display.dark-mode"
        let pinned = MenuBarItem(
            tag: MenuBarItemTag(namespace: .menuBarAgent, title: darkMode, instanceIndex: 0),
            windowID: 21, ownerPID: 1, sourcePID: nil, bounds: .zero, title: "Dark Mode", isOnScreen: true
        )
        let frame = CGRect(x: 1250, y: 0, width: 24, height: 24)
        var bar = MechanismPositionStore.BarOverflow()
        bar.drawn = [DrawnItem(kind: .systemItem, frame: frame, ownerPID: 1, identifier: darkMode + ":51AF06CF-28BB-497D-94A1-33DD3AFA9A3A")]
        #expect(MechanismPositionStore.drawnFrame(of: pinned, certainKey: nil, on: bar) == frame)
        // Two instances of it: which is which can't be told.
        bar.drawn.append(DrawnItem(kind: .systemItem, frame: CGRect(x: 1220, y: 0, width: 24, height: 24), ownerPID: 1, identifier: darkMode + ":93F5A0FD-661F-4CCB-919F-8AAB320E6380"))
        #expect(MechanismPositionStore.drawnFrame(of: pinned, certainKey: nil, on: bar) == nil)
    }

    @Test("An Apple item left of the overflow chevron is refused, and one with no chevron to its left is not")
    func overflowedMatch() {
        var bar = MechanismPositionStore.BarOverflow()
        bar.edge = 124
        let wifi = MenuBarItem(
            tag: MenuBarItemTag(namespace: .menuBarAgent, title: "com.apple.menuextra.wifi", instanceIndex: 0),
            windowID: 9, ownerPID: 1, sourcePID: nil, bounds: .zero, title: "Wi-Fi", isOnScreen: true
        )
        bar.drawn = [DrawnItem(kind: .systemItem, frame: CGRect(x: 30, y: 0, width: 24, height: 24), ownerPID: 1, identifier: "com.apple.menuextra.wifi")]
        #expect(MechanismPositionStore.drawnFrame(of: wifi, certainKey: nil, on: bar) == nil, "overflowed")
        bar.edge = nil
        #expect(MechanismPositionStore.drawnFrame(of: wifi, certainKey: nil, on: bar) != nil, "no chevron: nothing is overflowed")
    }

    @Test("A MenuBarAgent item is found by its AX identifier only when exactly one drawn item has it")
    func systemItemIdentifier() {
        let wifi = MenuBarItem(
            tag: MenuBarItemTag(namespace: .menuBarAgent, title: "com.apple.menuextra.wifi", instanceIndex: 0),
            windowID: 9, ownerPID: 1, sourcePID: nil, bounds: .zero, title: "Wi-Fi", isOnScreen: true
        )
        var bar = MechanismPositionStore.BarOverflow()
        let frame = CGRect(x: 1310, y: 0, width: 24, height: 24)
        bar.drawn = [DrawnItem(kind: .systemItem, frame: frame, ownerPID: 1, identifier: "com.apple.menuextra.wifi")]
        #expect(MechanismPositionStore.drawnFrame(of: wifi, certainKey: nil, on: bar) == frame)
        bar.drawn.append(DrawnItem(kind: .systemItem, frame: CGRect(x: 1270, y: 0, width: 24, height: 24), ownerPID: 1, identifier: "com.apple.menuextra.wifi"))
        #expect(MechanismPositionStore.drawnFrame(of: wifi, certainKey: nil, on: bar) == nil, "two of them: which is which can't be told")
        bar.drawn = [DrawnItem(kind: .systemItem, frame: frame, ownerPID: 1, identifier: "com.apple.menuextra.battery")]
        #expect(MechanismPositionStore.drawnFrame(of: wifi, certainKey: nil, on: bar) == nil, "no drawn item has its identifier")
    }
}
