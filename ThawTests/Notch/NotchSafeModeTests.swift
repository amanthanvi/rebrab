//
//  NotchSafeModeTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCore
import Testing
@testable import Thaw

/// Safe mode across simulated launches, each a new NotchSafeMode on the same store.
@MainActor
struct NotchSafeModeTests {
    private let suiteName = "NotchSafeModeTests.\(UUID().uuidString)"

    private func withStore(_ body: (UserDefaults) -> Void) {
        let store = UserDefaults(suiteName: suiteName)!
        body(store)
        store.removePersistentDomain(forName: suiteName)
    }

    /// One launch that crashes while starting part: its marker is left behind.
    private func crashingLaunch(_ store: UserDefaults, part: String) -> NotchSafeMode {
        let launch = NotchSafeMode(store: store)
        launch.beginLaunch()
        launch.markStarting(part)
        return launch
    }

    @Test("Two launch-stamped crashes in a module's start keep it off")
    func twoCrashesKeepAModuleOff() {
        withStore { store in
            _ = crashingLaunch(store, part: "shelf")
            let second = crashingLaunch(store, part: "shelf")
            #expect(!second.isKeptOff("shelf"))
            let third = NotchSafeMode(store: store)
            third.beginLaunch()
            #expect(third.isKeptOff("shelf"))
            #expect(third.newlyBlamed == ["shelf"])
        }
    }

    @Test("A clean quit in between clears the strike")
    func cleanQuitClears() {
        withStore { store in
            _ = crashingLaunch(store, part: "shelf")
            let clean = NotchSafeMode(store: store)
            clean.beginLaunch()
            clean.markStarting("shelf")
            clean.clearAll()
            _ = crashingLaunch(store, part: "shelf")
            let next = NotchSafeMode(store: store)
            next.beginLaunch()
            #expect(!next.isKeptOff("shelf"))
        }
    }

    // MARK: Call markers (S10 plan §10)

    /// One launch that crashes inside a module's risky call, after its startup marker cleared.
    private func crashingCall(_ store: UserDefaults, part: String) -> NotchSafeMode {
        let launch = NotchSafeMode(store: store)
        launch.beginLaunch()
        launch.markStarting(part)
        launch.clear(part)
        launch.callMarker(for: part, name: "brightness").start()
        return launch
    }

    @Test("A crash inside a call strikes its module, after the startup marker cleared; two keep it off")
    func callMarkerStrikesItsModule() {
        withStore { store in
            _ = crashingCall(store, part: "huds")
            let second = crashingCall(store, part: "huds")
            #expect(second.hasStrike("huds"), "The call marker counted against huds itself")
            #expect(!second.isKeptOff("huds"))
            let third = NotchSafeMode(store: store)
            third.beginLaunch()
            #expect(third.isKeptOff("huds"))
            #expect(third.newlyBlamed == ["huds"])
            #expect(!third.isKeptOff("huds~brightness"), "No part of its own")
        }
    }

    @Test("Only the call's return clears its marker: not the startup clear, not a clean quit")
    func onlyTheCallClearsIt() {
        withStore { store in
            let launch = NotchSafeMode(store: store)
            launch.beginLaunch()
            let marker = launch.callMarker(for: "huds", name: "brightness")
            let key = NotchSafeMode.callMarkerKey("huds", "brightness")
            marker.start()
            launch.clear("huds")
            launch.clearAll()
            #expect(store.string(forKey: key) == launch.launchID, "A quit that began during the call leaves it")
            marker.end()
            #expect(store.object(forKey: key) == nil)
            let ran = marker.around { 7 }
            #expect(ran == 7)
            #expect(store.object(forKey: key) == nil, "Around stores it only while the body runs")
            let next = NotchSafeMode(store: store)
            next.beginLaunch()
            #expect(!next.hasStrike("huds"))
        }
    }

    @Test("A call marker from an older launch counts nothing; one from the last launch counts once with the startup marker")
    func callMarkerStamps() {
        withStore { store in
            store.set("older", forKey: NotchSafeMode.callMarkerKey("huds", "brightness"))
            store.set("last", forKey: NotchSafeMode.lastLaunchKey)
            let launch = NotchSafeMode(store: store)
            launch.beginLaunch()
            #expect(!launch.hasStrike("huds"))
            #expect(store.object(forKey: NotchSafeMode.callMarkerKey("huds", "brightness")) == nil, "Read and removed")
            launch.markStarting("huds")
            launch.callMarker(for: "huds", name: "brightness").start()
            let next = NotchSafeMode(store: store)
            next.beginLaunch()
            #expect(next.record.strikes["huds"] == 1)
        }
    }

    @Test("A call marker's name keeps only letters and digits")
    func callMarkerKeyName() {
        #expect(NotchSafeMode.callMarkerKey("huds", "first set!") == "notch.huds~firstset.starting")
    }

    @Test("Surviving markers stage their modules")
    func severalSurvivorsStartSerially() {
        withStore { store in
            let crash = NotchSafeMode(store: store)
            crash.beginLaunch()
            crash.markStarting("weather")
            crash.markStarting("calendar")
            let next = NotchSafeMode(store: store)
            next.beginLaunch()
            #expect(next.staged == ["calendar", "weather"])
        }
    }

    @Test("Two shell crashes keep the whole suite off, and a retry lets it start")
    func shellCrashes() {
        withStore { store in
            _ = crashingLaunch(store, part: SafeModeLedger.shell)
            _ = crashingLaunch(store, part: SafeModeLedger.shell)
            let next = NotchSafeMode(store: store)
            next.beginLaunch()
            #expect(next.isShellKeptOff)
            next.retry(SafeModeLedger.shell)
            #expect(!next.isShellKeptOff)
            let after = NotchSafeMode(store: store)
            after.beginLaunch()
            #expect(!after.isShellKeptOff)
        }
    }

    @Test("A marker left by an older launch counts no strike")
    func staleMarker() {
        withStore { store in
            store.set("an-older-launch", forKey: NotchSafeMode.markerKey("shelf"))
            store.set("the-last-launch", forKey: NotchSafeMode.lastLaunchKey)
            let next = NotchSafeMode(store: store)
            next.beginLaunch()
            #expect(next.record.strikes["shelf"] == nil)
            #expect(store.object(forKey: NotchSafeMode.markerKey("shelf")) == nil)
        }
    }
}
