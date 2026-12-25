//
//  OtherManagersTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
@testable import Thaw
import Testing
import ThawModuleKit

/// A listed process that counts how often it is asked its name, which is a round trip to LaunchServices.
private nonisolated final class NamedApp: NSRunningApplication, @unchecked Sendable {
    let bundle: String?
    let name: String?
    private(set) var nameAsked = 0

    init(_ bundle: String?, _ name: String?) {
        self.bundle = bundle
        self.name = name
        super.init()
    }

    override var processIdentifier: pid_t { getpid() }
    override var bundleIdentifier: String? { bundle }
    override var isTerminated: Bool { false }
    override var localizedName: String? {
        nameAsked += 1
        return name
    }
}

@MainActor
@Suite("Other menu bar managers in the running list")
struct OtherManagersTests {
    private static let own = "com.amanthanvi.rebrab"

    /// What the coexistence rule makes of a list with these apps in it.
    private func named(_ apps: [NamedApp], own: String? = Self.own) -> [String] {
        let running = RunningAppList(list: { apps }, watch: { _ in { /* Nothing is watched. */ } })
        return MenuBarControlSession.conflictingManagers(
            among: MenuBarControlSession.otherManagers(among: running.apps(), ownBundleIdentifier: own),
            ownBundleIdentifier: own
        )
    }

    @Test("Another manager is noticed under the name it runs with, or its bundle ID if it has none", arguments: [
        ("com.surteesstudios.Bartender", "Bartender 6"), ("com.surteesstudios.Bartender-setapp", "Bartender 7 Setapp"),
        ("com.stonerl.Thaw", "Thaw"), ("com.stonerl.Thaw.nightly", "Thaw Nightly"), ("com.amanthanvi.rebrab.dev", "Rebrab Dev"),
        ("com.amanthanvi.rebrab.mechanism-ctl", nil),
    ])
    func otherManager(bundle: String, name: String?) {
        let others = [NamedApp("com.example.editor", "Editor"), NamedApp(nil, "tool")]
        #expect(named([others[0], NamedApp(bundle, name), others[1]]) == [name ?? bundle])
        #expect(others.allSatisfy { $0.nameAsked == 0 }, "only the manager is asked its name")
    }

    @Test("This build, its own parts, managers that only get the launch alert, and other apps are ignored")
    func ignored() {
        let apps = [
            NamedApp(Self.own, "Rebrab"), NamedApp(Self.own + ".module.triggers", "Rebrab Triggers"), NamedApp("com.jordanbaird.Ice", "Ice"),
            NamedApp("com.example.Bartender", "Bartender"), NamedApp("com.apple.finder", "Finder"), NamedApp(nil, "Bartender"),
        ]
        #expect(named(apps).isEmpty)
        #expect(apps.allSatisfy { $0.nameAsked == 0 })
        // The same list, read by another build of Rebrab: now the first one is the other manager.
        #expect(named(apps, own: Self.own + ".dev") == ["Rebrab"])
    }

    @Test("The rule is given the same managers as when it was handed every app with its name")
    func sameAsEveryApp() {
        let bundles: [String?] = [
            "com.surteesstudios.Bartender", "com.stonerl.Thaw.dev", Self.own, Self.own + ".dev", Self.own + ".widgets", "com.example.app", nil,
        ]
        let apps = bundles.enumerated().map { NamedApp($1, "App \($0)") }
        for own in [Self.own, Self.own + ".dev", "com.amanthanvi.rebrab-test", nil] {
            let every = apps.map { (bundleIdentifier: $0.bundle, name: $0.name, isTerminated: false) }
            #expect(named(apps, own: own) == MenuBarControlSession.conflictingManagers(among: every, ownBundleIdentifier: own))
        }
    }
}
