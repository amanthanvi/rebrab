//
//  NativeOverflowWiringTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import os
import Testing
@testable import Thaw

/// The section controller's isNativeOverflowActive and nativeOverflowControlBounds (M2 S3): from the store's last bar
/// read and the probe's memo, held back for NativeOverflowFilter.hold before a change shows.
@MainActor
@Suite(.serialized)
struct NativeOverflowWiringTests {
    private let chevron = CGRect(x: 995, y: 1, width: 18, height: 30)

    @Test("The filter reports the first state at once and a flip of activity only once it has held")
    func theFilterHolds() {
        var filter = NativeOverflowFilter()
        let start = ContinuousClock.now
        #expect(filter.report(.inactive, at: start) == .inactive)
        #expect(filter.report(.active(controls: [chevron]), at: start + .milliseconds(100)) == .inactive, "held back")
        #expect(filter.report(.unknown, at: start + .milliseconds(500)) == .inactive, "unknown keeps what was reported")
        #expect(filter.report(.active(controls: [chevron]), at: start + .milliseconds(700)) == .inactive)
        #expect(filter.report(.active(controls: [chevron]), at: start + .milliseconds(2300)).isActive, "held for 1.5 s")
        let moved = CGRect(x: 1001, y: 1, width: 18, height: 30)
        #expect(filter.report(.active(controls: [moved]), at: start + .milliseconds(2400)).controls == [moved], "moved controls show at once")
        // A flicker shorter than the hold never shows.
        #expect(filter.report(.inactive, at: start + .milliseconds(2500)).isActive)
        #expect(filter.report(.active(controls: [moved]), at: start + .milliseconds(2600)).isActive)
        #expect(filter.report(.inactive, at: start + .milliseconds(3000)).isActive, "the flicker started again")
    }

    /// A bar that draws one item of B collapsed behind MenuBarAgent's overflow indicator, and the Clock; it counts its
    /// reads.
    final class ChevronBar: BarReading, @unchecked Sendable {
        private let count = OSAllocatedUnfairLock(initialState: 0)
        var reads: Int { count.withLock { $0 } }

        func snapshot() throws -> MenuBarSnapshot {
            count.withLock { $0 += 1 }
            return MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: [
                DrawnItem(kind: .statusItem, frame: CGRect(x: 980, y: 0, width: 32, height: 33), ownerPID: 21, bundleID: "com.example.b", childIndex: 0),
                DrawnItem(kind: .overflowIndicator, frame: CGRect(x: 995, y: 1, width: 18, height: 30), ownerPID: 1,
                          identifier: ItemResolver.overflowIndicatorIdentifier, childIndex: 1),
                DrawnItem(kind: .systemItem, frame: CGRect(x: 1557, y: 0, width: 151, height: 33), ownerPID: 1, identifier: "com.apple.menuextra.clock", childIndex: 2),
            ])
        }

        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot {
            try snapshot()
        }
    }

    /// #76, session 1: the Rebrab Bar opened on a Hidden reveal and said "Nothing in Hidden yet." while the overflow
    /// overlay concealed six Visible items, which were then out of reach.
    @Test("Hidden in the Rebrab Bar lists the Visible items automatic overflow conceals, after its own", .scratchDefaults)
    func hiddenListsTheOverflowConcealedItems() {
        let manager = MenuBarItemManager(barSettling: BarSettling())
        let hidden = item("h", "H", x: 900), visibleA = item("va", "VA", x: 1000), visibleB = item("vb", "VB", x: 1030)
        manager.itemCache[.hidden] = [hidden]
        manager.itemCache[.visible] = [visibleA, visibleB]
        let concealed: Set = [MenuBarItemTag.canonicalPersistentIdentifier(visibleA.uniqueIdentifier)]
        let listed = ThawBarItems.items(in: .hidden, itemManager: manager, switchedOff: [], replacedOriginals: [], overflowConcealed: concealed)
        #expect(listed.map(\.title) == ["H", "VA"])
        #expect(ThawBarItems.items(in: .hidden, itemManager: manager, switchedOff: [], replacedOriginals: []).map(\.title) == ["H"])
        #expect(ThawBarItems.items(in: .alwaysHidden, itemManager: manager, switchedOff: [], replacedOriginals: [], overflowConcealed: concealed).isEmpty)
    }

    private func item(_ name: String, _ title: String, x: CGFloat) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.\(name)"), title: title, instanceIndex: 0),
            windowID: CGWindowID(x), ownerPID: 100, sourcePID: 200,
            bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: title, isOnScreen: true
        )
    }
}
