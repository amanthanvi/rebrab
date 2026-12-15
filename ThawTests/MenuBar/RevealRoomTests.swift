//
//  RevealRoomTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarModel
import Testing
@testable import Thaw

/// Hiding Shown items, or those left of Rebrab's icon, while Hidden is revealed (MB-SEC-045, 079; M2 S8).
@Suite struct RevealRoomTests {
    private let icon = "com.amanthanvi.rebrab.dev:Thaw.ControlItem.Visible"
    private let assignment: [String: MenuBarSectionName] = [
        "com.example.left:L": .visible,
        "com.example.right:R": .visible,
        "com.example.hidden:H": .hidden,
        "com.example.always:A": .alwaysHidden,
        // One app with an item in Visible and one in Hidden.
        "com.example.split:S1": .visible,
        "com.example.split:S2": .hidden,
        "com.apple.MenuBarAgent:WiFi": .visible,
        "com.apple.TextInputMenuAgent:Item-0": .visible,
        "com.amanthanvi.rebrab.dev:Thaw.ControlItem.Visible": .visible,
    ]
    private let own: Set = ["com.amanthanvi.rebrab.dev"]

    private func plan(revealed: MenuBarSectionName?, room: HidingPlan.RevealRoom) -> HidingPlan {
        HidingPlan.make(assignment: assignment, revealed: revealed, ownBundleIDs: own, room: room)
    }

    @Test("With the rule off, a reveal of Hidden conceals only Always Hidden, as before")
    func offChangesNothing() {
        let plain = HidingPlan.make(assignment: assignment, revealed: .hidden, ownBundleIDs: own)
        #expect(plan(revealed: .hidden, room: .none) == plain)
        #expect(plain.hiddenApps == ["com.example.always"])
    }

    @Test("Hide Shown: while Hidden is revealed, the apps in Visible are hidden; macOS's items and Rebrab's stay")
    func hideShown() {
        let revealed = plan(revealed: .hidden, room: .shown)
        #expect(revealed.hiddenApps == ["com.example.left", "com.example.right", "com.example.always"])
        #expect(revealed.hiddenSystemTitles.isEmpty, "Wi-Fi stays")
        #expect(!revealed.hiddenApps.contains("com.apple.TextInputMenuAgent"))
        #expect(revealed.shownApps.isSuperset(of: ["com.example.hidden", "com.example.split"]))
        // The split app's Hidden item is revealed, so the app stays shown, and Layout marks it split.
        #expect(revealed.splitApps.contains("com.example.split"))
        #expect(revealed.concealedIdentifiers.isSuperset(of: ["com.example.left:L", "com.example.right:R"]))
        // Revealing Always Hidden (or Hidden through Visible's icon) makes room the same way.
        #expect(plan(revealed: .alwaysHidden, room: .shown).hiddenApps == ["com.example.left", "com.example.right"])
        #expect(plan(revealed: .visible, room: .shown).hiddenApps.contains("com.example.left"))
    }

    @Test("Nothing revealed: the rule conceals nothing more")
    func onlyWhileRevealed() {
        #expect(plan(revealed: nil, room: .shown) == HidingPlan.make(assignment: assignment, revealed: nil, ownBundleIDs: own))
    }

    @Test("Left of the icon: only the Visible apps left of Rebrab's icon are hidden, and none without the icon")
    func leftOfTheIcon() {
        let order = ["com.example.left:L", "com.apple.TextInputMenuAgent:Item-0", icon, "com.example.right:R", "com.example.split:S1"]
        let revealed = plan(revealed: .hidden, room: .leftOfIcon(visibleOrder: order, icon: icon))
        #expect(revealed.hiddenApps == ["com.example.left", "com.example.always"])
        #expect(revealed.shownApps.isSuperset(of: ["com.example.right", "com.example.split", "com.apple.TextInputMenuAgent"]))
        let noIcon = plan(revealed: .hidden, room: .leftOfIcon(visibleOrder: order.filter { $0 != icon }, icon: icon))
        #expect(noIcon == plan(revealed: .hidden, room: .none), "without the icon in the order, nothing more is hidden")
    }

    @Test("A Present still shows its app while the rule makes room")
    func presentsWin() {
        let revealed = HidingPlan.make(
            assignment: assignment, revealed: .hidden, presenting: ["com.example.left"], presentingIdentifiers: ["com.example.left:L"],
            ownBundleIDs: own, room: .shown
        )
        #expect(!revealed.hiddenApps.contains("com.example.left") && revealed.hiddenApps.contains("com.example.right"))
    }
}
