//
//  ThawBarKeyboardSessionItemsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// MB-SB-011 (merge with the identity-based keyboard model): `endSession()`, the end a pointer show gives a keyboard session it
/// replaced, keeps the listed item IDs, unlike `end()`, whose close is followed by a new listing. A keyboard show on the same
/// listing then highlights its first tile at once, with no listing in between to re-supply the IDs.
@MainActor
@Suite("A pointer show ends the keyboard session and keeps the items")
struct ThawBarKeyboardSessionItemsTests {
    private let tiles = ["tile0", "tile1", "tile2"]

    @Test("endSession keeps the items, so a keyboard show on the same listing highlights the first tile at once")
    func endSessionKeepsTheItems() {
        let focus = ThawBarKeyboardFocus()
        focus.update(itemIDs: tiles, arrangement: .row)
        focus.begin()
        #expect(focus.isActive && focus.index == 0)
        focus.endSession()
        #expect(!focus.isActive && focus.index == nil, "the session is over")
        focus.begin()
        #expect(focus.isActive && focus.index == 0, "the IDs are still known: no new listing is needed")
    }

    @Test("end() clears the items, so the next keyboard show waits for its listing")
    func endClearsTheItems() {
        let focus = ThawBarKeyboardFocus()
        focus.update(itemIDs: tiles, arrangement: .row)
        focus.begin()
        focus.end()
        focus.begin()
        #expect(focus.isActive && focus.index == nil, "nothing to highlight until the new listing arrives")
        focus.update(itemIDs: tiles, arrangement: .row)
        #expect(focus.index == 0, "the new listing's first tile is highlighted")
    }
}
