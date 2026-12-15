//
//  ThawBarAppIconBadgeTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SB-017: which items the Rebrab Bar badges with their app's icon, and which process the icon comes from. The
/// mapping is pure; no app's icon is read.
@MainActor
@Suite("Rebrab Bar app icon badge")
struct ThawBarAppIconBadgeTests {
    private static func item(_ namespace: MenuBarItemTag.Namespace, owner: pid_t = 300, source: pid_t? = 400) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: namespace, title: "Item-0"),
            windowID: 7,
            ownerPID: owner,
            sourcePID: source,
            bounds: CGRect(x: 900, y: 0, width: 24, height: 24),
            title: "Item-0",
            isOnScreen: true
        )
    }

    @Test("A third-party app's item takes its icon from the process that made it")
    func appItemUsesItsSourceProcess() {
        let source = ThawBarAppIconBadge.source(for: Self.item(.string("com.example.Weatherly")))
        #expect(source == .init(pid: 400, bundleIdentifier: "com.example.Weatherly", requiresBundleMatch: false))
    }

    @Test("With no source process, the window owner stands in, but only if it is the app the item names")
    func ownerStandsInOnlyForItsOwnApp() {
        let owner = ThawBarAppIconBadge.source(for: Self.item(.string("com.example.Weatherly"), source: nil))
        #expect(owner == .init(pid: 300, bundleIdentifier: "com.example.Weatherly", requiresBundleMatch: true))
        // An item that names no app has nothing to match its owner against.
        #expect(ThawBarAppIconBadge.source(for: Self.item(.uuid(UUID()), source: nil)) == nil)
        #expect(ThawBarAppIconBadge.source(for: Self.item(.null, source: nil)) == nil)
    }

    @Test("Apple's system items, whose process is a host and not the module's app, get no badge")
    func appleSystemItemsGetNone() {
        for namespace: MenuBarItemTag.Namespace in [.menuBarAgent, .controlCenter, .systemUIServer, .textInputMenuAgent] {
            #expect(ThawBarAppIconBadge.source(for: Self.item(namespace)) == nil, "\(namespace)")
        }
        // An Apple agent that isn't running is treated as a system host, as the concealment rules treat it.
        #expect(ThawBarAppIconBadge.source(for: Self.item(.string("com.apple.rebrab-test-not-running-agent"))) == nil)
    }

    @Test("Rebrab's own items and its stand-ins get no badge")
    func rebrabsOwnItemsGetNone() {
        #expect(ThawBarAppIconBadge.source(for: Self.item(.thaw)) == nil)
        #expect(ThawBarAppIconBadge.source(for: Self.item(.string(ThawMenuBarIdentity.bundleIdentifier))) == nil)
        for standIn in [SystemExtraStandIn.focus, .timeMachine, .airDrop, .userSwitcher] {
            #expect(ThawBarAppIconBadge.source(for: Self.item(.string(standIn.bundleIdentifier))) == nil, "\(standIn)")
        }
    }

    @Test("A prune drops a gone process and its icon, keeps an icon another running process of its app uses")
    func pruneDropsGoneProcesses() {
        // 500, an agent app that quit without a terminate notification; 600 and 601, two processes of one app; 700,
        // a process that gets no badge.
        let keys: [pid_t: String?] = [500: "com.example.Agent", 600: "com.example.Helper", 601: "com.example.Helper", 700: String?.none]
        let icons = ["com.example.Agent": "agent icon", "com.example.Helper": "helper icon"]

        let afterAgentQuit = ThawBarAppIconBadge.pruned(keysByPID: keys, iconsByKey: icons, running: [600, 601, 700])
        #expect(afterAgentQuit.keysByPID[500] == nil, "the gone agent's pid is forgotten")
        #expect(afterAgentQuit.iconsByKey["com.example.Agent"] == nil, "and so is its icon")
        #expect(afterAgentQuit.iconsByKey["com.example.Helper"] == "helper icon")
        #expect(afterAgentQuit.keysByPID[700] == String??.some(nil), "a running process's no-badge answer is kept")

        let afterOneHelperQuit = ThawBarAppIconBadge.pruned(keysByPID: afterAgentQuit.keysByPID, iconsByKey: afterAgentQuit.iconsByKey, running: [601])
        #expect(afterOneHelperQuit.keysByPID[600] == nil)
        #expect(afterOneHelperQuit.iconsByKey["com.example.Helper"] == "helper icon", "601 still uses it")
    }

    @Test("After a prune, a reused pid isn't served the quit app's key")
    func reusedPIDIsLookedUpAgain() {
        let pruned = ThawBarAppIconBadge.pruned(keysByPID: [500: "com.example.Agent"], iconsByKey: ["com.example.Agent": 1], running: [])
        // The lookup finds no entry for 500, so it reads the new process (and its bundle) again.
        #expect(pruned.keysByPID.isEmpty)
        #expect(pruned.iconsByKey.isEmpty)
    }

    @Test("The setting is off by default, and saved under its own key")
    func settingIsOffByDefault() {
        #expect(Defaults.DefaultValue.showAppIconsInThawBar == false)
        #expect(Defaults.Key.showAppIconsInThawBar.rawValue == "ShowAppIconsInThawBar")
        #expect(SettingsURIHandler.keyTable["showAppIconsInThawBar"] != nil)
    }
}
