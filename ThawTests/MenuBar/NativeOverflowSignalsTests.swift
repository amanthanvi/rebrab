//
//  NativeOverflowSignalsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

/// macOS's own overflow as the app reads it (M2 S3), and the items the notch suite's reserved right ear covers
/// (MB-OVF-010).
@Suite struct NativeOverflowSignalsTests {
    private let main = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    private let external = CGRect(x: 1728, y: 0, width: 1920, height: 1080)

    /// The live probe's full bar (2026-11-25): a fixture's item collapsed behind MenuBarAgent's indicator.
    private var fullBar: MenuBarSnapshot {
        MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: [
            DrawnItem(kind: .statusItem, frame: CGRect(x: 980, y: 0, width: 32, height: 33), ownerPID: 21, bundleID: "com.example.b", childIndex: 0),
            DrawnItem(kind: .overflowIndicator, frame: CGRect(x: 995, y: 1, width: 18, height: 30), ownerPID: 1,
                      identifier: ItemResolver.overflowIndicatorIdentifier, childIndex: 1),
            DrawnItem(kind: .systemItem, frame: CGRect(x: 1548, y: 0, width: 160, height: 33), ownerPID: 1, identifier: "com.apple.menuextra.clock", childIndex: 2),
        ])
    }

    @Test("The probe's three readings map to found, none and unfinished")
    func theProbesReading() {
        let chevron = CGRect(x: 995, y: 1, width: 18, height: 30)
        #expect(NativeOverflowSignals.sweep(.present([chevron])) == .found([chevron]))
        #expect(NativeOverflowSignals.sweep(.absent) == .none)
        #expect(NativeOverflowSignals.sweep(.unavailable) == .unfinished)
    }

    @Test("The main display goes by MenuBarAgent's read; another display, or a hidden bar's empty read, by the probe")
    func eachDisplaysSource() {
        let chevron = CGRect(x: 3200, y: 0, width: 18, height: 24)
        #expect(NativeOverflowSignals.state(on: main, barRead: fullBar, probe: .absent).controls == [CGRect(x: 995, y: 1, width: 18, height: 30)])
        #expect(NativeOverflowSignals.state(on: external, barRead: fullBar, probe: .present([chevron])) == .active(controls: [chevron]))
        let hidden = MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: [])
        #expect(NativeOverflowSignals.state(on: main, barRead: hidden, probe: .unavailable) == .unknown)
        #expect(NativeOverflowSignals.state(on: main, barRead: nil, probe: .absent) == .inactive)
    }

    @Test("Items whose middle is under the Island's reserved right ear count as overflowed; others, and other displays', don't")
    func itemsUnderTheReservedEar() {
        let display = CGRect(x: 0, y: 0, width: 1352, height: 878)
        let ear = CGRect(x: 756, y: 0, width: 34, height: 32)
        var snapshot = MenuBarCapacitySnapshot(
            displayID: 1, displayBounds: display, notchFrame: CGRect(x: 596, y: 0, width: 160, height: 32),
            applicationMenuFrame: nil, trailingBoundary: 1300, overflowControlBounds: []
        )
        snapshot.reservedBounds = [ear]
        let under = item("u", x: 760), edge = item("e", x: 780), clear = item("c", x: 900)
        #expect(snapshot.itemsUnderReservation([under, edge, clear]).map(\.title) == ["u"], "e's middle, 792, is right of the ear")
        snapshot.reservedBounds = [CGRect(x: 2000, y: 0, width: 34, height: 32)]
        #expect(snapshot.itemsUnderReservation([under]).isEmpty)
    }

    private func item(_ title: String, x: CGFloat) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.\(title)"), title: title, instanceIndex: 0),
            windowID: CGWindowID(x), ownerPID: 100, sourcePID: 200,
            bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: title, isOnScreen: true
        )
    }
}
