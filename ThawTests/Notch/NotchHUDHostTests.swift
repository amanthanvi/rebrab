//
//  NotchHUDHostTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import NotchAudio
import NotchCore
import Testing
@testable import Thaw

/// The app's half of the HUDs' admission (S10 plan §4).
@MainActor
@Suite(.serialized, .scratchDefaults)
struct NotchHUDHostTests {
    private let suiteName = "NotchHUDHostTests.\(UUID().uuidString)"

    private func controller(quiet: @escaping @Sendable () async throws -> Bool = { false }) -> NotchSuiteController {
        let store = UserDefaults(suiteName: suiteName)!
        let settings = NotchSettings(store: store)
        return NotchSuiteController(
            settings: settings,
            safeMode: NotchSafeMode(store: store, launchID: UUID().uuidString),
            modules: [],
            markerWait: {},
            screens: { [] },
            usesSystemPermissions: false,
            focusQuiet: NotchFocusQuiet(read: quiet)
        )
    }

    private func cleanUp() {
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
    }

    @Test("With no Island there's no target; nothing is placed; Quiet is unknown until a read")
    func withoutAnIsland() {
        defer { cleanUp() }
        let suite = controller()
        let host = suite.makeHUDHost()
        #expect(host.islandAdmission(1) == .refused(.noTarget))
        #expect(!host.isPlaced(ActivityID(module: "huds", key: "hud"), "notch-1"))
        #expect(host.quietState() == nil, "Unknown before the first read")
    }

    @Test("Quiet the notch's known state reaches the HUDs; a failed read makes it unknown")
    func quietState() async {
        defer { cleanUp() }
        let focus = FocusState()
        let suite = controller {
            if focus.fails { throw CancellationError() }
            return focus.quiets
        }
        let host = suite.makeHUDHost()
        suite.focusQuiet.start()
        defer { suite.focusQuiet.stop() }
        await suite.focusQuiet.refresh()
        #expect(host.quietState() == false)
        focus.quiets = true
        await suite.focusQuiet.refresh()
        #expect(host.quietState() == true)
        focus.fails = true
        await suite.focusQuiet.refresh()
        #expect(host.quietState() == nil)
    }

    @Test("An admission watcher hears every input change until it stops")
    func watchers() {
        defer { cleanUp() }
        let suite = controller()
        let host = suite.makeHUDHost()
        var heard: [HUDInputKind] = []
        let stop = host.observeAdmissionInputs { heard.append($0) }
        suite.hudInputsChanged(.invalidate)
        suite.hudInputsChanged(.refresh)
        #expect(heard == [.invalidate, .refresh], "Each says what kind of signal it is")
        stop()
        suite.hudInputsChanged(.invalidate)
        #expect(heard.count == 2)
    }

    @Test("The strict lookup's failure cases: no identifier, one no attached display has, and one two displays answer to")
    func strictLookupRule() {
        let uuids: [CGDirectDisplayID: String] = [1: "AAAA", 2: "BBBB", 3: "bbbb"]
        let lookup = { (identifier: String?, displays: [CGDirectDisplayID]) in
            NotchSuiteController.strictActiveMenuBarDisplay(identifier: identifier, displays: displays, uuid: { uuids[$0] })
        }
        #expect(lookup("aaaa", [1, 2]) == 1, "Case doesn't matter")
        #expect(lookup(nil, [1, 2]) == nil, "Missing: never the main display")
        #expect(lookup("CCCC", [1, 2]) == nil, "Detached")
        #expect(lookup("BBBB", [1, 2, 3]) == nil, "Ambiguous")
        #expect(lookup("AAAA", []) == nil)
    }

    @Test("The strict active display never falls back to a display that isn't attached")
    func strictDisplay() {
        if let display = NotchSuiteController.strictActiveMenuBarDisplay() {
            #expect(Bridging.activeDisplayIDs().contains(display))
        }
    }
}
