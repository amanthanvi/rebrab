//
//  WalkedSystemItemsTests.swift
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

/// S1's follow-ups (#30's body): after a walk, a system item it doesn't list is gone only when the walk listed
/// MenuBarAgent's named items (and no unnamed extra) and the edit's bar read no longer shows it (barStillShows); a cached
/// namesake it doesn't list frees a listed item only when it can't still exist (namesakeMayRemain).
extension UnnamedItemOrderTests {
    /// A system item of MenuBarAgent's, cached at x, which the walk may or may not list.
    func systemItem(_ identifier: String, x: Double) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .menuBarAgent, title: identifier, instanceIndex: 0),
            windowID: CGWindowID(x * 10) + 7, ownerPID: 1, sourcePID: nil,
            bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: identifier, isOnScreen: true
        )
    }

    /// The order plan for [Wi-Fi, W, Clock] on bar, after walk, with W moved; Wi-Fi has no table key (keyless).
    private func wifiPlan(_ bar: Bar, walk: (MenuBarItem, MenuBarItem, MenuBarItem, MenuBarItem) -> [MenuBarItem]) throws
        -> (plan: MechanismPositionStore.OrderPlan, place: MechanismPositionStore.BarPlace?) {
        let (store, _, directory) = make(Self.laidOut, bar: bar)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (w, b0, b1, clock) = items()
        let wifi = systemItem("com.apple.menuextra.wifi", x: 1300)
        let table = try #require(store.readTable())
        let peers = [w, b0, b1, clock, wifi]
        return WalkedScope.$listed.withValue(WalkedScope.Listed(walk(w, b0, b1, clock))) {
            ExplicitLayoutEdit.perform {
                EditScope.$moved.withValue([MenuBarItemTag.canonicalPersistentIdentifier(w.uniqueIdentifier)]) {
                    (store.plannedKeys(of: [wifi, w, clock], in: table, peers: peers),
                     store.barPlaces(among: [wifi], in: table, peers: peers)[wifi.uniqueIdentifier])
                }
            }
        }
    }

    /// Council round 1 on #50, 1: a walk MenuBarAgent answered only in part took a drawn, keyless Wi-Fi off the bar,
    /// so the order spread past it. The edit's own bar read keeps it.
    @Test("A system item a walk misses stays a barrier while the bar read still shows it, by its identifier or its frame")
    func aSystemItemTheBarStillShowsStaysABarrier() throws {
        let listsClock = { (w: MenuBarItem, b0: MenuBarItem, b1: MenuBarItem, clock: MenuBarItem) in [w, b0, b1, clock] }
        for entry: Bar.SystemEntry in [.wifi, .unidentified] {
            let (plan, place) = try wifiPlan(Bar(systemEntry: entry), walk: listsClock)
            #expect(place == .bar, "\(entry)")
            #expect(plan.hasUnknownMember, "\(entry): Wi-Fi is drawn with no key, so the order may not pass it")
            #expect(plan.sequence.contains(nil), "\(entry)")
        }
        // Truly gone from the bar read: the module now under its cached frame is one the walk lists. No barrier, and
        // the order spreads, as the PR intends.
        let (gone, gonePlace) = try wifiPlan(Bar(systemEntry: .other)) { w, b0, b1, clock in
            [w, b0, b1, clock, self.systemItem("com.apple.menuextra.bluetooth", x: 1300)]
        }
        #expect(gonePlace == .hidden && !gone.hasUnknownMember && !gone.sequence.contains(nil))
        // Round 3: the same with a pinned Control Center control under the frame, which the walk titles by its stable
        // identity while the bar read's identifier carries the instance UUID.
        let (goneChrono, goneChronoPlace) = try wifiPlan(Bar(systemEntry: .chrono)) { w, b0, b1, clock in
            [w, b0, b1, clock, self.systemItem(Bar.darkMode, x: 1300)]
        }
        #expect(goneChronoPlace == .hidden && !goneChrono.hasUnknownMember)
        // Round 2, 4: an entry under its cached frame identified as something the walk doesn't list may be the same
        // item under another stored name (retitled), so it stays a barrier.
        let (retitled, retitledPlace) = try wifiPlan(Bar(systemEntry: .other), walk: listsClock)
        #expect(retitledPlace == .bar && retitled.hasUnknownMember)
        // A walk with an unnamed MenuBarAgent extra takes no system item off: Wi-Fi's frame on that entry counts.
        let (extra, extraPlace) = try wifiPlan(Bar(systemEntry: .other)) { w, b0, b1, clock in
            [w, b0, b1, clock, self.systemItem("Item-0", x: 1200)]
        }
        #expect(extraPlace == .bar && extra.hasUnknownMember)
    }

    @Test("Without a bar read, no system item is taken off the bar")
    func noBarReadTakesNothingOff() throws {
        let bar = Bar(systemEntry: .wifi)
        bar.failsReads = true
        let (plan, place) = try wifiPlan(bar) { w, b0, b1, clock in [w, b0, b1, clock] }
        #expect(place == .overflow, "fails closed: every item counts as overflowed")
        #expect(plan.ordered.isEmpty, "with no bar read nothing is written: no key resolves for writing")
    }

    @Test("After a walk, a cached namesake it doesn't list doesn't make the listed item ambiguous")
    func anUnlistedNamesakeDoesNotBlockResolve() throws {
        let (store, _, directory) = make(Self.laidOut)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (w, b0, b1, clock) = items()
        let staleTwin = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.w"), title: "W", instanceIndex: 1),
            windowID: 99_001, ownerPID: 100, sourcePID: Self.wPID,
            bounds: CGRect(x: 1300, y: 0, width: 24, height: 24), title: "W", isOnScreen: true
        )
        let table = try #require(store.readTable())
        let peers = [w, b0, b1, clock, staleTwin]
        #expect(store.resolve(w, in: table, peers: peers) == nil, "without a walk, a namesake still makes it ambiguous")
        WalkedScope.$listed.withValue(WalkedScope.Listed([w, b0, b1, clock])) {
            #expect(store.resolve(w, in: table, peers: peers) == ItemKey("status:com.example.w::W"))
        }
        WalkedScope.$listed.withValue(WalkedScope.Listed([w, b0, b1, clock, staleTwin])) {
            #expect(store.resolve(w, in: table, peers: peers) == nil, "a namesake the walk lists still does")
        }
    }

    /// Council round 1 on #50, 3: a namesake the walk misses may still exist; then it keeps the listed item ambiguous.
    @Test("An unlisted namesake at the listed item's place, or with its process drawing more than the walk lists, still blocks resolve")
    func aNamesakeThatMayRemainStillBlocks() throws {
        let (w, b0, b1, clock) = items()
        let twin = { (x: Double) in
            MenuBarItem(
                tag: MenuBarItemTag(namespace: .string("com.example.w"), title: "W", instanceIndex: 1),
                windowID: 99_002, ownerPID: 100, sourcePID: Self.wPID,
                bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: "W", isOnScreen: true
            )
        }
        let walk = WalkedScope.Listed([w, b0, b1, clock])
        // At W's own place: what a renumbered walk looks like.
        let (store, _, directory) = make(Self.laidOut)
        defer { try? FileManager.default.removeItem(at: directory) }
        let table = try #require(store.readTable())
        WalkedScope.$listed.withValue(walk) {
            #expect(store.resolve(w, in: table, peers: [w, b0, b1, clock, twin(1328)]) == nil)
        }
        // Elsewhere, while W's process draws two items and the walk lists one for W's app.
        let (drawing, _, drawingDirectory) = make(Self.laidOut, bar: Bar(drawsWTwin: true))
        defer { try? FileManager.default.removeItem(at: drawingDirectory) }
        let drawingTable = try #require(drawing.readTable())
        WalkedScope.$listed.withValue(walk) {
            #expect(drawing.resolve(w, in: drawingTable, peers: [w, b0, b1, clock, twin(1300)]) == nil)
        }
    }

    /// Council round 2 on #50, 5: the Chrono control clause, by its stable identity, with the cached frame elsewhere.
    @Test("A Control Center control a walk misses stays drawn while the bar read lists its stable identity")
    func aChronoControlIsKnownByItsStableIdentity() {
        let axIdentifier = ":com.apple.controlcenter:com.apple.controls.display:com.apple.controls.display.dark-mode:51AF06CF-28BB-497D-94A1-33DD3AFA9A3A"
        let stable = ":com.apple.controlcenter:com.apple.controls.display:com.apple.controls.display.dark-mode"
        let control = systemItem(stable, x: 1200)
        let drawn = [DrawnItem(kind: .systemItem, frame: CGRect(x: 1300, y: 0, width: 24, height: 24), ownerPID: 1, identifier: axIdentifier, childIndex: 0)]
        let (w, b0, b1, clock) = items()
        WalkedScope.$listed.withValue(WalkedScope.Listed([w, b0, b1, clock])) {
            #expect(MechanismPositionStore.isDrawn(control, among: drawn))
            #expect(!MechanismPositionStore.isDrawn(systemItem(":com.apple.controlcenter:other", x: 1200), among: drawn))
        }
    }

    /// Council round 2 on #50, 1: for a concealed app, the walk lists neither instance and the bar draws neither, so no
    /// guard fired and instance 0 took the name key main refused.
    @Test("A concealed app's item with a concealed twin isn't written by name")
    func aConcealedTwinStillBlocks() throws {
        var table = Self.afterTheSwap
        table["status:com.example.c::C"] = 400
        let (store, preferences, directory) = make(table)
        defer { try? FileManager.default.removeItem(at: directory) }
        let walk = walkAfterTheSwap()
        let concealed = app("c", "C", x: 1100, pid: Self.cPID)
        let twin = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.c"), title: "C", instanceIndex: 1),
            windowID: 99_003, ownerPID: 100, sourcePID: Self.cPID,
            bounds: CGRect(x: 1080, y: 0, width: 24, height: 24), title: "C", isOnScreen: true
        )
        let written = onTheWalk(walk.walked, moved: [concealed]) {
            store.applyOrder(desiredOrder: [walk.w, concealed].map(\.uniqueIdentifier), liveItems: walk.live + [concealed, twin], experimentalSystemItemHiding: false)
        }
        #expect(!written.contains("status:com.example.c::C"))
        #expect(value("status:com.example.c::C", in: preferences) == 400)
    }

    /// Council round 2 on #50, 2: after a relaunch the cached twin has the old process ID, and the real twin, in the
    /// overflow, the new one; counting only the cached one's process freed the item.
    @Test("A cached twin under an old process ID still blocks while the new process draws more than the walk lists")
    func aRelaunchedTwinStillBlocks() throws {
        let (store, _, directory) = make(Self.laidOut, bar: Bar(drawsWTwin: true))
        defer { try? FileManager.default.removeItem(at: directory) }
        let (w, b0, b1, clock) = items()
        let staleTwin = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.w"), title: "W", instanceIndex: 1),
            windowID: 99_004, ownerPID: 100, sourcePID: 999_999,
            bounds: CGRect(x: 1200, y: 0, width: 24, height: 24), title: "W", isOnScreen: true
        )
        let table = try #require(store.readTable())
        WalkedScope.$listed.withValue(WalkedScope.Listed([w, b0, b1, clock])) {
            #expect(store.resolve(w, in: table, peers: [w, b0, b1, clock, staleTwin]) == nil)
        }
    }

    /// Council round 3 on #50, 1: an empty bar read (the system bar auto-hidden) can't vouch that an unlisted namesake
    /// elsewhere is gone, so it still blocks, as on main.
    @Test("An empty bar read keeps an unlisted namesake elsewhere blocking")
    func anEmptyReadKeepsANamesakeBlocking() throws {
        let (w, b0, b1, clock) = items()
        let twin = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.w"), title: "W", instanceIndex: 1),
            windowID: 99_006, ownerPID: 100, sourcePID: Self.wPID,
            bounds: CGRect(x: 1200, y: 0, width: 24, height: 24), title: "W", isOnScreen: true
        )
        let walk = WalkedScope.Listed([w, b0, b1, clock])
        let key = ItemKey("status:com.example.w::W")
        do {
            // On a full read the counts agree, so the twin elsewhere is stale and W resolves.
            let (store, _, directory) = make(Self.laidOut)
            defer { try? FileManager.default.removeItem(at: directory) }
            let table = try #require(store.readTable())
            WalkedScope.$listed.withValue(walk) {
                #expect(store.resolve(w, in: table, peers: [w, b0, b1, clock, twin]) == key)
            }
        }
        let bar = Bar()
        bar.emptiesReads = true
        let (store, _, directory) = make(Self.laidOut, bar: bar)
        defer { try? FileManager.default.removeItem(at: directory) }
        let table = try #require(store.readTable())
        WalkedScope.$listed.withValue(walk) {
            #expect(store.resolve(w, in: table, peers: [w, b0, b1, clock], forWriting: false) == key,
                    "with no namesake, W still resolves by its name on an empty read")
            #expect(store.resolve(w, in: table, peers: [w, b0, b1, clock, twin], forWriting: false) == nil)
        }
    }

    /// Council round 2 on #50, 5: the namesake guard's no-bar-read branch.
    @Test("Without a bar read an unlisted namesake still blocks")
    func aNamesakeBlocksWithoutABarRead() throws {
        let bar = Bar()
        let (store, _, directory) = make(Self.laidOut, bar: bar)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (w, b0, b1, clock) = items()
        let twin = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.w"), title: "W", instanceIndex: 1),
            windowID: 99_005, ownerPID: 100, sourcePID: Self.wPID,
            bounds: CGRect(x: 1300, y: 0, width: 24, height: 24), title: "W", isOnScreen: true
        )
        let table = try #require(store.readTable())
        bar.failsReads = true
        WalkedScope.$listed.withValue(WalkedScope.Listed([w, b0, b1, clock])) {
            #expect(store.resolve(w, in: table, peers: [w, b0, b1, clock, twin], forWriting: false) == nil)
            #expect(store.resolve(w, in: table, peers: [w, b0, b1, clock], forWriting: false) == ItemKey("status:com.example.w::W"))
        }
    }
}
