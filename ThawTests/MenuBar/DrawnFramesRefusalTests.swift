//
//  DrawnFramesRefusalTests.swift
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

/// What the item spotlight refuses to outline, and the edges of what it accepts.
extension DrawnFramesTests {
    private func named(_ title: String, windowID: CGWindowID) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.a"), title: title, instanceIndex: 0),
            windowID: windowID, ownerPID: 100, sourcePID: Self.pid("a"),
            bounds: CGRect(x: 1300, y: 0, width: 24, height: 24), title: title, isOnScreen: true
        )
    }

    /// An app that draws two named items, read with `table`: by default A at x = 1340 by its value and B at 1300.
    private func frames(table: [String: Double], layout: CountingBar.Layout = .twoItemsOfOneApp) async -> (a: CGRect?, b: CGRect?) {
        let bar = CountingBar()
        bar.layout = layout
        let (store, directory) = store(bar, table: table)
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = named("A", windowID: 11)
        let b = named("B", windowID: 12)
        let frames = await store.drawnFrames(among: [a, b], peers: [a, b])
        return (frames?[a.uniqueIdentifier], frames?[b.uniqueIdentifier])
    }

    @Test("An owner's frames are refused when any of its pairings may be a sibling's, and kept when every pairing is certain")
    func keyItDoesNotDraw() async {
        let clock = "module:Clock"
        let left = CGRect(x: 1300, y: 0, width: 24, height: 24)
        let right = CGRect(x: 1340, y: 0, width: 24, height: 24)
        // Three keys, two drawn, values that aren't the drawn distances (198.5 and 222.5): both are paired by nearest value.
        let three = await frames(table: [
            clock: 0, "status:com.example.a::A": 200, "status:com.example.a::B": 230, "status:com.example.a::C": 500,
        ])
        #expect(three.a == nil)
        #expect(three.b == nil)
        // The same with the values at the drawn distances: exact matches, so both are outlined.
        let exact = await frames(table: [
            clock: 0, "status:com.example.a::A": 198.5, "status:com.example.a::B": 222.5, "status:com.example.a::C": 500,
        ])
        #expect(exact.a == right)
        #expect(exact.b == left)
        // B was written to the right of an unmoved A, and MenuBarAgent redrew without rewriting A's value: the item drawn on
        // the right (B) matches A's old 198.5 exactly, and the one on the left gets B by nearest value. Neither is trusted.
        let moved = await frames(table: [
            clock: 0, "status:com.example.a::A": 198.5, "status:com.example.a::B": 99, "status:com.example.a::C": 500,
        ])
        #expect(moved.a == nil)
        #expect(moved.b == nil)
        // Fewer keys than drawn items: the item MenuBarAgent hasn't keyed yet takes A's key by nearest value.
        let unkeyed = await frames(table: [clock: 0, "status:com.example.a::A": 222.5])
        #expect(unkeyed.a == nil)
        #expect(unkeyed.b == nil)
        // The same with A's value exact: A isn't flagged, but the other item has no key, so A's frame isn't trusted either.
        let exactBesideUnkeyed = await frames(table: [clock: 0, "status:com.example.a::A": 198.5])
        #expect(exactBesideUnkeyed.a == nil)
        // Two keys, two drawn: MenuBarAgent draws by rank, so the lower value is the rightmost.
        let two = await frames(table: [clock: 0, "status:com.example.a::A": 200, "status:com.example.a::B": 230])
        #expect(two.a == right)
        #expect(two.b == left)
        // Two keys with the same value: the tie is broken by key name, which may swap them.
        let tied = await frames(table: [clock: 0, "status:com.example.a::A": 200, "status:com.example.a::B": 200])
        #expect(tied.a == nil)
        #expect(tied.b == nil)
    }

    @Test("An app with an item in the overflow: tied values or a broken overflow chain refuse its frames, a normalized table keeps them")
    func siblingInTheOverflow() async {
        let clock = "module:Clock"
        let other = "status:com.example.b::B"
        let onBar = CGRect(x: 1300, y: 0, width: 24, height: 24)
        // Normalized: A on the bar at 222.5, B continuing the overflow chain at 246.5.
        let normalized = await frames(
            table: [clock: 0, other: 198.5, "status:com.example.a::A": 222.5, "status:com.example.a::B": 246.5],
            layout: .appWithAnOverflowedItem
        )
        #expect(normalized.a == onBar)
        // The same with a stale key the app no longer draws: a different count, but the bar item matches exactly and the
        // overflowed one has its place in the chain, so A is still outlined.
        let stale = await frames(
            table: [clock: 0, other: 198.5, "status:com.example.a::A": 222.5, "status:com.example.a::B": 246.5, "status:com.example.a::C": 500],
            layout: .appWithAnOverflowedItem
        )
        #expect(stale.a == onBar)
        // A tie: rank pairing breaks it by key name, so the item on the bar gets B with an exact value. Not trusted.
        let tied = await frames(
            table: [clock: 0, other: 198.5, "status:com.example.a::A": 222.5, "status:com.example.a::B": 222.5],
            layout: .appWithAnOverflowedItem
        )
        #expect(tied.a == nil)
        #expect(tied.b == nil)
        // B was written right of A (210) and MenuBarAgent pushed A into the overflow without rewriting the values: the item
        // on the bar matches A's old 222.5 exactly, and the overflowed one has no place in the chain. Not trusted.
        let displaced = await frames(
            table: [clock: 0, other: 198.5, "status:com.example.a::A": 222.5, "status:com.example.a::B": 210, "status:com.example.a::C": 500],
            layout: .appWithAnOverflowedItem
        )
        #expect(displaced.a == nil)
        #expect(displaced.b == nil)
    }

    @Test("A pinned control whose bar entry reads as neither a system item nor a pill is still found by its identifier, and a status item or the chevron is not")
    func controlOfAnyOtherKind() {
        let darkMode = ":com.apple.controlcenter:com.apple.controls.display:com.apple.controls.display.dark-mode"
        let pinned = MenuBarItem(
            tag: MenuBarItemTag(namespace: .menuBarAgent, title: darkMode, instanceIndex: 0),
            windowID: 21, ownerPID: 1, sourcePID: nil, bounds: .zero, title: "Dark Mode", isOnScreen: true
        )
        let frame = CGRect(x: 1250, y: 0, width: 24, height: 24)
        var bar = MechanismPositionStore.BarOverflow()
        for kind in [DrawnItem.Kind.other, .systemItem, .liveActivity] {
            bar.drawn = [DrawnItem(kind: kind, frame: frame, ownerPID: 1, identifier: darkMode + ":51AF06CF-28BB-497D-94A1-33DD3AFA9A3A")]
            #expect(MechanismPositionStore.drawnFrame(of: pinned, certainKey: nil, on: bar) == frame, "\(kind)")
        }
        for kind in [DrawnItem.Kind.statusItem, .overflowIndicator] {
            bar.drawn = [DrawnItem(kind: kind, frame: frame, ownerPID: 1, identifier: darkMode)]
            #expect(MechanismPositionStore.drawnFrame(of: pinned, certainKey: nil, on: bar) == nil, "\(kind)")
        }
        // Two accepted entries of different kinds with the identifier: not exactly one, so neither.
        bar.drawn = [
            DrawnItem(kind: .systemItem, frame: frame, ownerPID: 1, identifier: darkMode),
            DrawnItem(kind: .other, frame: frame.offsetBy(dx: 40, dy: 0), ownerPID: 1, identifier: darkMode),
        ]
        #expect(MechanismPositionStore.drawnFrame(of: pinned, certainKey: nil, on: bar) == nil)
        // Two instances of it, told apart only by their UUIDs: which is which can't be told.
        bar.drawn = ["51AF06CF-28BB-497D-94A1-33DD3AFA9A3A", "93F5A0FD-661F-4CCB-919F-8AAB320E6380"].enumerated().map { index, uuid in
            DrawnItem(kind: .systemItem, frame: frame.offsetBy(dx: -30 * CGFloat(index), dy: 0), ownerPID: 1, identifier: "\(darkMode):\(uuid)")
        }
        #expect(MechanismPositionStore.drawnFrame(of: pinned, certainKey: nil, on: bar) == nil)
    }

    @Test("A Live Activity pill, with the real capture's frames, is outlined only while no chevron shows")
    func pillWithAndWithoutChevron() {
        let pill = MenuBarItem(
            tag: MenuBarItemTag(namespace: .menuBarAgent, title: "live-activity-pill-example", instanceIndex: 0),
            windowID: 31, ownerPID: 1, sourcePID: nil, bounds: .zero, title: "Example", isOnScreen: true
        )
        // The capture (Fixtures/snapshot.json): the pill at 985...1049, the chevron at 1064...1082.
        let pillFrame = CGRect(x: 985, y: 0, width: 64, height: 24)
        let chevron = DrawnItem(
            kind: .overflowIndicator, frame: CGRect(x: 1064, y: 0, width: 18, height: 24), ownerPID: 1,
            identifier: ItemResolver.overflowIndicatorIdentifier, childIndex: 1
        )
        let entry = DrawnItem(kind: .liveActivity, frame: pillFrame, ownerPID: 1, identifier: "live-activity-pill-example", childIndex: 0)
        let withChevron = MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: [entry, chevron])
        var bar = MechanismPositionStore.BarOverflow()
        bar.edge = MechanismPositionStore.overflowEdge(of: withChevron)
        bar.drawn = MechanismPositionStore.barItems(of: withChevron)
        #expect(bar.edge == 1082)
        #expect(MechanismPositionStore.drawnFrame(of: pill, certainKey: nil, on: bar) == nil, "left of the chevron")
        let withoutChevron = MenuBarSnapshot(agentPID: 1, barFrame: withChevron.barFrame, items: [entry])
        bar.edge = MechanismPositionStore.overflowEdge(of: withoutChevron)
        bar.drawn = MechanismPositionStore.barItems(of: withoutChevron)
        #expect(bar.edge == nil)
        #expect(MechanismPositionStore.drawnFrame(of: pill, certainKey: nil, on: bar) == pillFrame, "no chevron: nothing is overflowed")
    }

    @Test("A frame 0.3 pt left of the overflow edge is right of it, and one 0.7 pt left is not: the half point of slack")
    func slack() {
        let a = item("a", x: 480)
        var bar = MechanismPositionStore.BarOverflow()
        bar.edge = 124
        bar.drawn = [DrawnItem(kind: .statusItem, frame: CGRect(x: 123.7, y: 0, width: 24, height: 24), ownerPID: Self.pid("a"))]
        #expect(MechanismPositionStore.drawnFrame(of: a, certainKey: nil, on: bar) != nil)
        bar.drawn = [DrawnItem(kind: .statusItem, frame: CGRect(x: 123.3, y: 0, width: 24, height: 24), ownerPID: Self.pid("a"))]
        #expect(MechanismPositionStore.drawnFrame(of: a, certainKey: nil, on: bar) == nil)
    }
}
