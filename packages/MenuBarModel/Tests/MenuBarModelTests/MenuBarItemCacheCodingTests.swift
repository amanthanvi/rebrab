//
//  MenuBarItemCacheCodingTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
@testable import MenuBarModel
import Testing

@Suite("Menu bar item cache coding")
struct MenuBarItemCacheCodingTests {
    private func item(_ title: String, windowID: UInt32, sourcePID: pid_t?) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.app"), title: title, windowID: windowID),
            windowID: windowID,
            ownerPID: 7,
            sourcePID: sourcePID,
            bounds: CGRect(x: 100.5, y: 0, width: 24, height: 22),
            title: title,
            isOnScreen: sourcePID != nil
        )
    }

    @Test("A cache survives being encoded and decoded, with its sections, their order and its display")
    func roundTrip() throws {
        var cache = MenuBarItemCache(displayID: 42)
        cache[.visible] = [item("Second", windowID: 2, sourcePID: 9), item("First", windowID: 1, sourcePID: nil)]
        cache[.alwaysHidden] = [item("Parked", windowID: 3, sourcePID: 11)]

        let decoded = try JSONDecoder().decode(MenuBarItemCache.self, from: JSONEncoder().encode(cache))

        #expect(decoded == cache)
        #expect(decoded.displayID == 42)
        #expect(decoded[.visible].map(\.title) == ["Second", "First"])
        #expect(decoded[.visible].first?.bounds == CGRect(x: 100.5, y: 0, width: 24, height: 22))
        #expect(decoded[.visible].map(\.sourcePID) == [9, nil])
        #expect(decoded[.hidden].isEmpty)
        #expect(decoded.item(withWindowID: 3)?.tag == cache[.alwaysHidden].first?.tag)
    }

    @Test("An empty cache with no display decodes to the same")
    func emptyRoundTrip() throws {
        let cache = MenuBarItemCache(displayID: nil)
        let decoded = try JSONDecoder().decode(MenuBarItemCache.self, from: JSONEncoder().encode(cache))
        #expect(decoded == cache)
        #expect(decoded.isEmpty)
        #expect(decoded.displayID == nil)
    }

    @Test("Bucket reads leave keys absent and in-place writes preserve earlier snapshots")
    func valueSemantics() throws {
        let empty = MenuBarItemCache(displayID: 42)
        var current = empty
        #expect(current[.hidden].isEmpty)
        #expect(current == empty)
        let first = item("First", windowID: 1, sourcePID: nil)
        let last = item("Last", windowID: 2, sourcePID: 9)
        current[.hidden].append(first)
        let snapshot = current
        current[.hidden].append(last)
        current[.visible].append(last)
        #expect(snapshot[.hidden] == [first])
        #expect(snapshot[.visible].isEmpty)
        #expect(empty.isEmpty)
        var expected = empty
        expected[.hidden] = [first, last]
        expected[.visible] = [last]
        #expect(Set([expected, current]).count == 1)
        #expect(try JSONDecoder().decode(MenuBarItemCache.self, from: JSONEncoder().encode(current)) == expected)
    }
}
