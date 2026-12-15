//
//  ItemHintNavigationTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Testing
@testable import Thaw

/// Walking the item hints with the arrow keys.
@Suite("Item hint navigation")
struct ItemHintNavigationTests {
    @Test("Right starts at the leftmost item and steps on, wrapping past the last")
    func next() {
        #expect(ItemHintNavigation.focus(after: .next, from: nil, count: 4) == 0)
        #expect(ItemHintNavigation.focus(after: .next, from: 0, count: 4) == 1)
        #expect(ItemHintNavigation.focus(after: .next, from: 3, count: 4) == 0)
    }

    @Test("Left starts at the rightmost item and steps back, wrapping past the first")
    func previous() {
        #expect(ItemHintNavigation.focus(after: .previous, from: nil, count: 4) == 3)
        #expect(ItemHintNavigation.focus(after: .previous, from: 3, count: 4) == 2)
        #expect(ItemHintNavigation.focus(after: .previous, from: 0, count: 4) == 3)
    }

    @Test("Home and End jump to the ends from anywhere")
    func ends() {
        #expect(ItemHintNavigation.focus(after: .first, from: 2, count: 5) == 0)
        #expect(ItemHintNavigation.focus(after: .last, from: nil, count: 5) == 4)
    }

    @Test("A single item keeps the focus; none leaves it nowhere")
    func edges() {
        #expect(ItemHintNavigation.focus(after: .next, from: 0, count: 1) == 0)
        #expect(ItemHintNavigation.focus(after: .previous, from: 0, count: 1) == 0)
        #expect(ItemHintNavigation.focus(after: .next, from: nil, count: 0) == nil)
        #expect(ItemHintNavigation.focus(after: .last, from: 3, count: 0) == nil)
    }

    @Test("The arrows, Home, End, Return, Enter and Space are the navigation keys; a letter is not")
    func keys() {
        #expect(ItemHintNavigation.key(forKeyCode: 123) == .move(.previous))
        #expect(ItemHintNavigation.key(forKeyCode: 124) == .move(.next))
        #expect(ItemHintNavigation.key(forKeyCode: 115) == .move(.first))
        #expect(ItemHintNavigation.key(forKeyCode: 119) == .move(.last))
        #expect([UInt16(36), 76, 49].allSatisfy { ItemHintNavigation.key(forKeyCode: $0) == .open })
        #expect(ItemHintNavigation.key(forKeyCode: 0) == nil, "A is a hint letter, not a motion")
        #expect(ItemHintNavigation.key(forKeyCode: 53) == nil, "Escape falls through and closes")
    }

    @Test("VoiceOver hears the name, the letter and the place along the bar")
    func announcement() {
        #expect(ItemHintNavigation.announcement(name: "Wi-Fi", letter: "d", position: 3, count: 12) == "Wi-Fi, D, 3 of 12")
    }
}
