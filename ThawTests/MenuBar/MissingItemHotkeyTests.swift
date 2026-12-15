//
//  MissingItemHotkeyTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw

/// An item's hotkey whose item isn't there says so (HK-018) rather than doing nothing.
@MainActor
@Suite("A hotkey for a missing item", .serialized, .windowsOffDesktop)
struct MissingItemHotkeyTests {
    @Test("The message names the app as not running when it isn't, and the item as not in the bar otherwise")
    func message() {
        let notRunning = String(localized: MenuBarManager.missingItemMessage(name: "Gone", appIsRunning: false))
        #expect(notRunning == "Gone isn’t running, so its menu bar item can’t open")
        for running: Bool? in [true, nil] {
            #expect(String(localized: MenuBarManager.missingItemMessage(name: "Shy", appIsRunning: running)) == "Shy isn’t in the menu bar right now")
        }
    }

    @Test("An item identifier's app and title are read from it; an item that isn't an app's has no app")
    func identifierParts() {
        #expect(MenuBarManager.bundleIdentifier(ofItem: "com.example.gone:Item-0") == "com.example.gone")
        #expect(MenuBarManager.bundleIdentifier(ofItem: "com.apple.MenuBarAgent:com.apple.menuextra.wifi") == nil)
        #expect(MenuBarManager.bundleIdentifier(ofItem: "RebrabGateD:GD1") == nil, "an executable name, not a bundle identifier")
        #expect(MenuBarManager.itemTitle(of: "com.example.gone:Status") == "Status")
        #expect(MenuBarManager.itemTitle(of: "plain") == "plain")
    }

    @Test("A hotkey whose item isn't in the bar shows why, for an app that isn't running")
    func missingItemSaysSo() {
        let manager = MenuBarManager()
        var announced: [String] = []
        let announce = RebrabHUD.announce
        RebrabHUD.announce = { announced.append($0) }
        defer {
            RebrabHUD.announce = announce
            RebrabHUD.dismiss()
        }
        manager.announceMissingItem("com.example.not-installed-anywhere:Status")
        #expect(announced == ["Status isn’t running, so its menu bar item can’t open"])
    }
}
