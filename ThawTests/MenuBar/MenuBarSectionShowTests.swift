//
//  MenuBarSectionShowTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// Where MenuBarSection.show opens a section: what the settings say, every time. Room, macOS's overflow and what the
/// caches hold at that moment never change it.
@MainActor
@Suite("MenuBarSection.show opens where the settings say", .serialized, .scratchDefaults)
struct MenuBarSectionShowTests {
    private let suites = ScratchSuites(prefix: "MenuBarSectionShowTests")

    @MainActor
    final class Presented {
        var names: [MenuBarSection.Name] = []
    }

    /// The sections hold their app state weakly: the test keeps each one alive.
    @MainActor
    final class Keep {
        var states: [AppState] = []
    }

    private let keep = Keep()

    /// Visible V1 and V2, Hidden H. "Hide Shown items" is on unless a test turns it off.
    private func make(
        _ name: MenuBarSection.Name,
        setting: RevealRoomSetting = .shown
    ) throws -> (MenuBarSection, RebrabSectionController, RevealRoomWiringTests.Hider, NSScreen) {
        let screen = try #require(NSScreen.main)
        let appState = AppState()
        keep.states.append(appState)
        appState.settings.layout.enableAlwaysHiddenSection = true
        let v1 = RevealRoomWiringTests.item("com.v1", "V1", x: 100, width: 30)
        let v2 = RevealRoomWiringTests.item("com.v2", "V2", x: 140)
        let hidden = RevealRoomWiringTests.item("com.h", "H", x: 60)
        var cache = MenuBarItemCache(displayID: screen.displayID)
        cache[.visible] = [v1, v2]
        cache[.hidden] = [hidden]
        appState.itemManager.itemCache = cache
        let context = RevealRoomWiringTests.Context()
        context.savedSectionOrder = ["visible": ["com.v1:V1", "com.v2:V2"], "hidden": ["com.h:H"]]
        context.liveItems = [v1, v2, hidden]
        context.displays[screen.displayID] = CGRect(x: 0, y: 0, width: 2000, height: 1000)
        context.gates.setting = setting
        let hider = RevealRoomWiringTests.Hider()
        let controller = try RebrabSectionController(context: context, hider: hider, defaults: #require(suites.make()), ownBundleIDs: [])
        appState.menuBarManager.sectionController = controller
        let section = MenuBarSection(name: name)
        section.attachForTesting(appState)
        return (section, controller, hider, screen)
    }

    /// Shows section; returns the sections the Rebrab Bar opened for.
    private func show(
        _ section: MenuBarSection,
        on screen: NSScreen,
        forcingInline: Bool = false,
        origin: RevealOrigin = .request
    ) -> [MenuBarSection.Name] {
        let presented = Presented()
        MenuBarSection.$rebrabBarForTesting.withValue({ presented.names.append($0) }) {
            section.show(forcingInline: forcingInline, on: screen, origin: origin)
        }
        return presented.names
    }

    /// What used to tip a reveal one way or the other: a full or an empty bar, another display's items, none at all.
    private func disturb(_ app: AppState, on screen: NSScreen) -> [(String, () -> Void)] {
        let wide = RevealRoomWiringTests.item("com.wide", "W", x: 20, width: 5000)
        return [
            ("as listed", {}),
            ("far more than fits", { app.itemManager.itemCache[.visible] = [wide] }),
            ("another display's items", {
                var other = MenuBarItemCache(displayID: screen.displayID &+ 1)
                other[.hidden] = [wide]
                app.itemManager.itemCache = other
            }),
            ("nothing listed", { app.itemManager.itemCache = MenuBarItemCache(displayID: screen.displayID) }),
        ]
    }

    @Test("A new install opens hidden items in the Rebrab Bar, whatever the menu bar holds")
    func barByDefault() throws {
        for name in [MenuBarSection.Name.visible, .hidden, .alwaysHidden] {
            let (section, controller, _, screen) = try make(name)
            let app = try #require(section.appState)
            for (state, change) in disturb(app, on: screen) {
                change()
                #expect(show(section, on: screen) == [name], "\(name), \(state)")
                #expect(controller.revealedSection == nil, "\(name), \(state): nothing moves in the menu bar")
            }
        }
    }

    @Test("In the menu bar means there every time, however little fits")
    func menuBarByChoice() throws {
        for name in [MenuBarSection.Name.visible, .hidden, .alwaysHidden] {
            for index in 0 ..< 4 {
                let (section, controller, _, screen) = try make(name, setting: .off)
                let app = try #require(section.appState)
                app.opensHiddenItemsInMenuBar()
                let (state, change) = disturb(app, on: screen)[index]
                change()
                #expect(show(section, on: screen).isEmpty, "\(name), \(state)")
                #expect(controller.revealedSection == (name == .alwaysHidden ? .alwaysHidden : .hidden), "\(name), \(state)")
            }
        }
    }

    @Test("Revealing again and again opens the same place")
    func repeatedReveals() throws {
        let (section, controller, _, screen) = try make(.hidden, setting: .off)
        try #require(section.appState).opensHiddenItemsInMenuBar()
        for _ in 0 ..< 6 {
            #expect(show(section, on: screen, origin: .gesture).isEmpty)
            #expect(controller.revealedSection == .hidden)
            controller.hideRevealedSections()
        }
    }

    @Test("Layout's automatic hiding opens the Bar, since only the Bar lists what it moved; Per-app hiding switches it off")
    func automaticHidingUsesTheBar() throws {
        let (section, controller, _, screen) = try make(.hidden, setting: .off)
        let app = try #require(section.appState)
        app.opensHiddenItemsInMenuBar()
        app.settings.layout.enableMenuBarItemOverflow = true
        #expect(show(section, on: screen) == [.hidden], "on, though nothing has been moved yet")
        app.settings.layout.enableNativeAppHiding = true
        #expect(show(section, on: screen).isEmpty)
        #expect(controller.revealedSection == .hidden)
    }

    @Test("Always Hidden can open in the Bar alone")
    func alwaysHiddenAlone() throws {
        for (name, opened) in [(MenuBarSection.Name.hidden, []), (.alwaysHidden, [MenuBarSection.Name.alwaysHidden])] {
            let (section, _, _, screen) = try make(name, setting: .off)
            let displays = try #require(section.appState).settings.displaySettings
            displays.choosePlacement(.menuBar)
            displays.globalConfiguration = displays.globalConfiguration.withUseThawBarForAlwaysHidden(true)
            #expect(show(section, on: screen) == opened)
        }
    }

    @Test("A reveal that has to be in the menu bar never opens the Bar, and makes no room")
    func forcedInline() async throws {
        let (section, controller, hider, screen) = try make(.hidden)
        #expect(show(section, on: screen, forcingInline: true).isEmpty)
        #expect(controller.revealedSection == .hidden)
        await controller.applyNow()
        #expect(hider.plans.last?.madeRoom.isEmpty == true)
    }

    @Test("A reveal in the menu bar makes the room Layout allows")
    func makesRoom() async throws {
        for name in [MenuBarSection.Name.visible, .hidden] {
            let (section, controller, hider, screen) = try make(name)
            try #require(section.appState).opensHiddenItemsInMenuBar()
            #expect(show(section, on: screen).isEmpty)
            await controller.applyNow()
            #expect(hider.plans.last?.madeRoom.isEmpty == false, "\(name): the reveal's cause and display went with it")
        }
    }

    @Test("Menus and gestures follow the choice while Always Show still requires a clear display")
    func alwaysShowStandsDown() {
        let app = AppState()
        app.opensHiddenItemsInMenuBar()
        let manager = app.menuBarManager
        manager.appState = app
        let controller = RecordingSectionController()
        controller.overflowDisplays = [42]
        manager.sectionController = controller
        #expect(!manager.shouldUseThawBar(for: 42), "macOS's overflow decides nothing")
        #expect(manager.shouldUseThawBar(for: 42, forAlwaysShow: true))
        #expect(!manager.shouldUseThawBar(for: 43, forAlwaysShow: true))
        app.settings.layout.enableMenuBarItemOverflow = true
        #expect(manager.shouldUseThawBar(for: 43))
        #expect(!manager.shouldUseThawBar(for: 43, forAlwaysShow: true), "nothing has been moved aside there")
    }

    @Test("Neither place gives a gesture access to a locked Hidden")
    func lockedHidden() throws {
        for placement in HiddenItemsPlacement.allCases {
            let (section, controller, _, screen) = try make(.hidden, setting: .off)
            let app = try #require(section.appState)
            app.settings.displaySettings.choosePlacement(placement)
            let script = RevealLockScript()
            let gate = RevealLockFixture.gate(script, RevealLockClock(), try #require(suites.make()))
            app.menuBarManager.revealGate = gate
            gate.attach(app.menuBarManager)
            #expect(show(section, on: screen, origin: .gesture).isEmpty)
            #expect(controller.revealedSection == nil)
            #expect(gate.isLocked(.hidden))
            #expect(script.asked == 0)
        }
    }
}
