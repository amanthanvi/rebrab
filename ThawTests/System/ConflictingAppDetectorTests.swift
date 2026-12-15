//
//  ConflictingAppDetectorTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Testing
@testable import Thaw

/// MB-SEC-027. Rebrab stands down for the three managers that share its mechanism and order table, and only warns,
/// at launch, about the others: "Continue Anyway" is the person's choice and Rebrab keeps hiding.
@MainActor
@Suite("Conflicting menu bar managers")
struct ConflictingAppDetectorTests {
    private typealias Running = ConflictingAppDetector.RunningApp

    private func running(_ ids: [String], terminated: Bool = false) -> [Running] {
        ids.map { (bundleIdentifier: $0, name: nil, isTerminated: terminated) }
    }

    // MARK: The launch alert's known list

    @Test("Each other known manager is named by the launch alert", arguments: [
        ("com.jordanbaird.Ice", "Ice"),
        ("com.dwarvesv.minimalbar", "Hidden Bar"),
        ("com.macpaw.CleanMyMac-setapp", "CleanMyMac Menu"),
        ("com.gaosun.BarTender", "iBar"),
        ("com.HyperartFlow.Barbee", "Barbee"),
        ("com.sanebar.app", "SaneBar"),
        ("com.mrmango1.Glow", "Glow"),
    ])
    func knownManagers(bundle: String, name: String) {
        #expect(ConflictingAppDetector.conflicts(among: running([bundle])) == [name])
    }

    @Test("Bartender in any edition and every Thaw build are named too")
    func bartenderAndThaw() {
        let ids = ["com.surteesstudios.Bartender", "com.surteesstudios.Bartender-setapp", "com.stonerl.Thaw", "com.stonerl.Thaw.dev", "com.stonerl.Thaw.nightly"]
        #expect(ConflictingAppDetector.conflicts(among: running(ids)) == ["Bartender", "Bartender", "Thaw", "Thaw", "Thaw"])
    }

    @Test("Other apps, terminated apps and apps without an identifier are not conflicts")
    func notConflicts() {
        #expect(ConflictingAppDetector.conflicts(among: running(["com.apple.finder", "com.amanthanvi.rebrab", "com.amanthanvi.rebrab.dev"])).isEmpty)
        #expect(ConflictingAppDetector.conflicts(among: running(["com.jordanbaird.Ice"], terminated: true)).isEmpty)
        let noIdentifier: [Running] = [(bundleIdentifier: nil, name: "Mystery", isTerminated: false)]
        #expect(ConflictingAppDetector.conflicts(among: noIdentifier).isEmpty)
    }

    // MARK: The alert

    @Test("Continue Anyway is the first button, so Return continues; Quit is the second")
    func alertButtons() {
        let alert = ConflictingAppDetector.makeWarning(for: ["Ice", "Bartender"])
        #expect(alert.buttons.map(\.title) == ["Continue Anyway", "Quit \(Constants.displayName)"])
        #expect(alert.buttons[0].keyEquivalent == "\r")
        #expect(alert.informativeText.contains("Ice and Bartender"))
    }

    @Test("No conflict raises no alert")
    func noConflictNoAlert() {
        var raised = false
        let proceeds = ConflictingAppDetector.showWarningIfNeeded(
            conflicts: [],
            run: { _ in raised = true; return .alertFirstButtonReturn },
            quit: { raised = true }
        )
        #expect(proceeds)
        #expect(!raised)
    }

    @Test("Continue Anyway goes on and does not quit")
    func continueAnyway() {
        var quit = false
        let proceeds = ConflictingAppDetector.showWarningIfNeeded(
            conflicts: ["Ice"],
            run: { _ in .alertFirstButtonReturn },
            quit: { quit = true }
        )
        #expect(proceeds)
        #expect(!quit)
    }

    @Test("Quit requests termination and stops the launch")
    func quitStops() {
        var quit = false
        let proceeds = ConflictingAppDetector.showWarningIfNeeded(
            conflicts: ["Ice"],
            run: { _ in .alertSecondButtonReturn },
            quit: { quit = true }
        )
        #expect(!proceeds)
        #expect(quit)
    }

    // MARK: Stand-down

    @Test("Bartender, a Thaw build and another Rebrab build make Rebrab stand down", arguments: [
        "com.surteesstudios.Bartender",
        "com.surteesstudios.Bartender-setapp",
        "com.stonerl.Thaw",
        "com.stonerl.Thaw.dev",
        "com.stonerl.Thaw.debug",
        "com.amanthanvi.rebrab",
        "com.amanthanvi.rebrab.dev",
    ])
    func standDown(bundle: String) {
        let own = "com.amanthanvi.rebrab.other"
        #expect(ConflictingAppDetector.sharesMechanism(bundle, ownBundleIdentifier: own))
        let found = MenuBarControlSession.conflictingManagers(among: running([bundle]), ownBundleIdentifier: own)
        #expect(found.count == 1)
    }

    @Test("The other known managers do not make Rebrab stand down: the launch alert's answer is the person's choice", arguments: [
        "com.jordanbaird.Ice",
        "com.dwarvesv.minimalbar",
        "com.macpaw.CleanMyMac-setapp",
        "com.gaosun.BarTender",
        "com.HyperartFlow.Barbee",
        "com.sanebar.app",
        "com.mrmango1.Glow",
        "com.apple.finder",
    ])
    func noStandDown(bundle: String) {
        let own = "com.amanthanvi.rebrab.dev"
        #expect(!ConflictingAppDetector.sharesMechanism(bundle, ownBundleIdentifier: own))
        #expect(MenuBarControlSession.conflictingManagers(among: running([bundle]), ownBundleIdentifier: own).isEmpty)
    }

    @Test("This build itself and a terminated manager never make Rebrab stand down")
    func ownAndTerminated() {
        let own = "com.amanthanvi.rebrab.dev"
        #expect(!ConflictingAppDetector.sharesMechanism(own, ownBundleIdentifier: own))
        #expect(MenuBarControlSession.conflictingManagers(among: running([own]), ownBundleIdentifier: own).isEmpty)
        #expect(MenuBarControlSession.conflictingManagers(among: running(["com.surteesstudios.Bartender"], terminated: true), ownBundleIdentifier: own).isEmpty)
    }

    @Test("Every manager the session stands down for also gets the launch alert")
    func standDownImpliesAlert() {
        for bundle in ["com.surteesstudios.Bartender", "com.stonerl.Thaw", "com.stonerl.Thaw.dev"] {
            #expect(ConflictingAppDetector.alertName(forBundleIdentifier: bundle) != nil)
        }
    }
}
