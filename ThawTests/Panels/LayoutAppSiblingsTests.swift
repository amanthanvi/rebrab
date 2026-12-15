//
//  LayoutAppSiblingsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import MenuBarModel
import Testing
@testable import Thaw

/// Layout's item inspector shows every other item of the same app with its section (MB-LAY-015).
@MainActor
@Suite("Same-app items in Layout")
struct LayoutAppSiblingsTests {
    /// An item of the app with this bundle identifier, or of MenuBarAgent's own with none.
    private func item(_ bundle: String?, _ title: String, x: CGFloat) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: bundle.map { .string($0) } ?? .menuBarAgent, title: title, instanceIndex: 0),
            windowID: CGWindowID(x) + 1, ownerPID: 100, sourcePID: 200,
            bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: title, isOnScreen: true
        )
    }

    @Test("An app's other items are listed with their sections, in section and bar order; the item itself isn't")
    func siblings() {
        let a0 = item("com.example.a", "A0", x: 100), a1 = item("com.example.a", "A1", x: 130)
        let a2 = item("com.example.a", "A2", x: 160), b = item("com.example.b", "B", x: 190)
        var cache = MenuBarItemCache(displayID: nil)
        cache[.visible] = [a0, b]
        cache[.hidden] = [a1]
        cache[.alwaysHidden] = [a2]
        let found = LayoutAppSiblings.of(a0, in: cache)
        #expect(found.map(\.item.tag.title) == ["A1", "A2"])
        #expect(found.map(\.section) == [.hidden, .alwaysHidden])
        #expect(LayoutAppSiblings.of(b, in: cache).isEmpty, "an app with one item has no siblings")
    }

    @Test("Apple's modules share MenuBarAgent's namespace, so they aren't listed as one app")
    func appleModulesAreNotOneApp() {
        let wifi = item(nil, "WiFi", x: 100), battery = item(nil, "Battery", x: 130)
        var cache = MenuBarItemCache(displayID: nil)
        cache[.visible] = [wifi, battery]
        #expect(LayoutAppSiblings.of(wifi, in: cache).isEmpty)
    }
}
