//
//  LayoutSuggestionsTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

@Suite("Layout suggestions")
struct LayoutSuggestionsTests {
    private func item(_ title: String, x: CGFloat = 100) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.\(title)"), title: title),
            windowID: 1,
            ownerPID: 100,
            sourcePID: 100,
            bounds: CGRect(x: x, y: 0, width: 24, height: 24),
            title: title,
            isOnScreen: true
        )
    }

    @Test("Only items mostly under the notch are reported")
    func reportsItemsBehindTheNotch() {
        let notch = CGRect(x: 600, y: 0, width: 200, height: 37)
        let under = item("Under", x: 700)
        let beside = item("Beside", x: 900)
        let result = LayoutSuggestions.itemsBehindNotch([under, beside], notchRects: [notch])
        #expect(result.map(\.title) == ["Under"])
    }

    private func littleSnitchItem() -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string(LayoutSuggestions.littleSnitchAgentBundleID), title: "Item-0"),
            windowID: 2,
            ownerPID: 200,
            sourcePID: 200,
            bounds: CGRect(x: 200, y: 0, width: 24, height: 24),
            title: "Item-0",
            isOnScreen: true
        )
    }

    @Test("Little Snitch running without an enumerated item is reported")
    func reportsMissingLittleSnitchItem() {
        let running: Set = [LayoutSuggestions.littleSnitchAgentBundleID, "com.example.Other"]
        #expect(LayoutSuggestions.littleSnitchItemIsMissing(runningBundleIDs: running, items: [item("Other")]))
    }

    @Test("Nothing is reported when its item is enumerated, when it is not running, or before any item is known")
    func staysQuietOtherwise() {
        let running: Set = [LayoutSuggestions.littleSnitchAgentBundleID]
        #expect(!LayoutSuggestions.littleSnitchItemIsMissing(runningBundleIDs: running, items: [item("Other"), littleSnitchItem()]))
        #expect(!LayoutSuggestions.littleSnitchItemIsMissing(runningBundleIDs: ["com.example.Other"], items: [item("Other")]))
        #expect(!LayoutSuggestions.littleSnitchItemIsMissing(runningBundleIDs: running, items: []))
    }
}

@MainActor
@Suite("Rebrab Bar keyboard focus")
struct ThawBarKeyboardFocusTests {
    private func ids(_ count: Int) -> [String] {
        (0 ..< count).map { "com.example.item:\($0)" }
    }

    @Test("Nothing is highlighted until the keyboard is used")
    func startsUnfocused() {
        let focus = ThawBarKeyboardFocus()
        let items = ids(3)
        focus.update(itemIDs: items, arrangement: .row)
        #expect(focus.focusedID == nil)
        #expect(focus.index == nil)
        focus.begin()
        #expect(focus.focusedID == items[0])
        #expect(focus.index == 0)
    }

    @Test("A row moves left and right, stops at the ends, and ignores up and down")
    func rowMovement() {
        let focus = ThawBarKeyboardFocus()
        let items = ids(3)
        focus.update(itemIDs: items, arrangement: .row)
        focus.begin()
        focus.move(dx: -1, dy: 0)
        #expect(focus.index == 0)
        focus.move(dx: 1, dy: 0)
        focus.move(dx: 1, dy: 0)
        focus.move(dx: 1, dy: 0)
        #expect(focus.index == 2)
        focus.move(dx: 0, dy: -1)
        #expect(focus.index == 2)
    }

    @Test("A grid moves a whole row with up and down")
    func gridMovement() {
        let focus = ThawBarKeyboardFocus()
        focus.update(itemIDs: ids(8), arrangement: .grid(columns: 3))
        focus.begin()
        focus.move(dx: 0, dy: 1)
        #expect(focus.index == 3)
        focus.move(dx: 1, dy: 0)
        #expect(focus.index == 4)
        focus.move(dx: 0, dy: 1)
        #expect(focus.index == 7)
    }

    @Test("Departing focused item clears highlight without shifting to a neighbor while keeping keyboard mode active")
    func departureClearsFocusWithoutNeighborShift() {
        let focus = ThawBarKeyboardFocus()
        let items = ids(5)
        focus.update(itemIDs: items, arrangement: .row)
        focus.begin()
        for _ in 0 ..< 4 {
            focus.move(dx: 1, dy: 0)
        }
        #expect(focus.focusedID == items[4])
        focus.update(itemIDs: Array(items.prefix(2)), arrangement: .row)
        #expect(focus.focusedID == nil)
        #expect(focus.index == nil)
        #expect(focus.isActive)
        // Return while unfocused does not fire on a neighbor.
        focus.activate()
        #expect(focus.pendingActivation == nil)
        // Next arrow re-enters focus cleanly.
        focus.move(dx: -1, dy: 0)
        #expect(focus.focusedID == items[1])
    }

    @Test("The pointer takes the highlight only while the keyboard is in use")
    func pointerTakesOver() {
        let focus = ThawBarKeyboardFocus()
        let items = ids(4)
        focus.update(itemIDs: items, arrangement: .row)
        focus.pointerEntered(items[2])
        #expect(focus.index == nil)
        focus.begin()
        focus.pointerEntered(items[2])
        #expect(focus.focusedID == items[2])
        #expect(focus.index == 2)
        focus.move(dx: 1, dy: 0)
        #expect(focus.focusedID == items[3])
        #expect(focus.index == 3)
    }

    @Test("Return captures the focused ID only while something is highlighted")
    func activation() {
        let focus = ThawBarKeyboardFocus()
        let items = ids(2)
        focus.update(itemIDs: items, arrangement: .row)
        focus.activate()
        #expect(focus.pendingActivation == nil)
        focus.begin()
        focus.activate()
        #expect(focus.pendingActivation?.itemID == items[0])
        #expect(focus.pendingActivation?.token == 1)
    }
}
