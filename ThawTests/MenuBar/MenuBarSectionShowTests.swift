//
//  MenuBarSectionShowTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

/// A reveal's presentation through MenuBarSection.show (#132 round 1, item 1): every reveal of Hidden, the icon's
/// included, counts what room would free. By default macOS's overflow opens the Bar unless a fit with room is known.
/// Always Hidden and a reveal forced inline ignore room.
@MainActor
@Suite("MenuBarSection.show with room", .serialized, .scratchDefaults)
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

    /// Visible V1 (30 pt) and V2 (24 pt), Hidden H (24 pt): 78 pt to show, 54 of it freed by "Hide Shown items".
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

    /// Shows section with a known capacity; returns the sections the Rebrab Bar opened for.
    private func show(
        _ section: MenuBarSection,
        on screen: NSScreen,
        available: CGFloat?,
        nativeOverflow: Bool = false,
        forcingInline: Bool = false,
        origin: RevealOrigin = .request
    ) -> [MenuBarSection.Name] {
        let presented = Presented()
        let capacity = RevealCapacity(available: available, answer: .inactive, nativeOverflow: nativeOverflow)
        MenuBarSection.$capacityForTesting.withValue(capacity) {
            MenuBarSection.$rebrabBarForTesting.withValue({ presented.names.append($0) }) {
                section.show(forcingInline: forcingInline, on: screen, origin: origin)
            }
        }
        return presented.names
    }

    @Test("The icon's reveal and Hidden's fit with room: inline, with the room made")
    func fitsWithRoom() async throws {
        for name in [MenuBarSection.Name.visible, .hidden] {
            let (section, controller, hider, screen) = try make(name)
            #expect(show(section, on: screen, available: 40).isEmpty, "\(name): inline")
            #expect(controller.revealedSection == .hidden)
            await controller.applyNow()
            #expect(hider.plans.last?.madeRoom.isEmpty == false, "\(name): the reveal's cause and display went with it")
        }
    }

    @Test("A reveal that overflows even with room opens the Rebrab Bar; without room it would have too")
    func overflowsWithRoom() throws {
        let (section, controller, _, screen) = try make(.visible)
        #expect(show(section, on: screen, available: 10) == [.visible])
        #expect(controller.revealedSection == nil)
        let (off, offController, _, offScreen) = try make(.visible, setting: .off)
        #expect(show(off, on: offScreen, available: 40) == [.visible], "the setting off: 78 pt don't fit in 40")
        #expect(offController.revealedSection == nil)
    }

    @Test("By default macOS's overflow opens the Rebrab Bar unless the reveal fits with room in the cached width")
    func nativeOverflow() throws {
        let (fits, fitsController, _, screen) = try make(.hidden)
        #expect(show(fits, on: screen, available: 40, nativeOverflow: true).isEmpty)
        #expect(fitsController.revealedSection == .hidden)
        let (tight, _, _, tightScreen) = try make(.hidden)
        #expect(show(tight, on: tightScreen, available: 10, nativeOverflow: true) == [.hidden])
        let (unknown, _, _, unknownScreen) = try make(.hidden)
        #expect(show(unknown, on: unknownScreen, available: nil, nativeOverflow: true) == [.hidden], "no cached width: no known fit")
        let (off, _, _, offScreen) = try make(.hidden, setting: .off)
        #expect(show(off, on: offScreen, available: 400, nativeOverflow: true) == [.hidden], "no room: as before")
    }

    @Test("With automatic opening off, a reveal that fits stays inline even when macOS shows overflow")
    func nativeOverflowOptOut() throws {
        for name in [MenuBarSection.Name.hidden, .visible, .alwaysHidden] {
            let (section, controller, _, screen) = try make(name, setting: .off)
            let app = try #require(section.appState)
            app.settings.thawBar.useThawBarOnNativeOverflow = false
            app.itemManager.itemCache[.alwaysHidden] = [RevealRoomWiringTests.item("com.a", "A", x: 20)]
            #expect(show(section, on: screen, available: 102, nativeOverflow: true).isEmpty)
            #expect(controller.revealedSection == (name == .alwaysHidden ? .alwaysHidden : .hidden))
        }
    }

    @Test("Turning off automatic opening never removes the fallback for a short or unmeasured bar")
    func nativeOverflowFallback() throws {
        let (section, controller, _, screen) = try make(.hidden, setting: .off)
        let app = try #require(section.appState)
        app.settings.thawBar.useThawBarOnNativeOverflow = false
        #expect(show(section, on: screen, available: 77, nativeOverflow: true) == [.hidden])
        #expect(show(section, on: screen, available: nil, nativeOverflow: true) == [.hidden])
        #expect(show(section, on: screen, available: 77) == [.hidden])
        #expect(controller.revealedSection == nil)
    }

    @Test("A display's explicit Bar choice and Rebrab's own overflow still open the Bar")
    func nativeOverflowIndependentChoices() throws {
        let (section, controller, _, screen) = try make(.visible, setting: .off)
        let app = try #require(section.appState)
        app.settings.thawBar.useThawBarOnNativeOverflow = false
        app.settings.displaySettings.globalConfiguration = .defaultConfiguration.withUseThawBar(true)
        #expect(show(section, on: screen, available: 400, nativeOverflow: true) == [.visible])
        app.settings.displaySettings.globalConfiguration = .defaultConfiguration.withUseThawBar(false)
        app.settings.layout.enableMenuBarItemOverflow = true
        controller.setOverflowHiddenIdentifiers(["com.v1:V1"])
        #expect(show(section, on: screen, available: 400, nativeOverflow: true) == [.visible])
        #expect(controller.revealedSection == nil)
    }

    @Test("A different display's measurements or an empty Hidden section cannot strand folded items")
    func nativeOverflowWithoutInlineItems() throws {
        let (section, controller, _, screen) = try make(.hidden, setting: .off)
        let app = try #require(section.appState)
        app.settings.thawBar.useThawBarOnNativeOverflow = false
        var other = MenuBarItemCache(displayID: screen.displayID &+ 1)
        other[.hidden] = app.itemManager.itemCache[.hidden]
        app.itemManager.itemCache = other
        #expect(show(section, on: screen, available: 400, nativeOverflow: true) == [.hidden])
        app.itemManager.itemCache = MenuBarItemCache(displayID: screen.displayID)
        #expect(show(section, on: screen, available: 400, nativeOverflow: true) == [.hidden])
        app.itemManager.itemCache[.hidden] = [RevealRoomWiringTests.item("com.h", "H", x: 20, width: 0)]
        #expect(show(section, on: screen, available: 400, nativeOverflow: true) == [.hidden])
        #expect(controller.revealedSection == nil)
    }

    @Test("Menus and gestures respect the overflow switch while Always Show still requires a clear display")
    func nativeOverflowPolicy() {
        let app = AppState()
        let manager = app.menuBarManager
        manager.appState = app
        let controller = RecordingSectionController()
        controller.overflowDisplays = [42]
        manager.sectionController = controller
        #expect(manager.shouldUseThawBar(for: 42))
        #expect(!manager.shouldUseThawBar(for: 43))
        app.settings.thawBar.useThawBarOnNativeOverflow = false
        #expect(!manager.shouldUseThawBar(for: 42))
        #expect(manager.shouldUseThawBar(for: 42, forAlwaysShow: true))
        #expect(!manager.shouldUseThawBar(for: 43, forAlwaysShow: true))
    }

    @Test("Turning off automatic opening grants a gesture no access to locked Hidden, even with room")
    func nativeOverflowLock() throws {
        let (section, controller, _, screen) = try make(.hidden, setting: .off)
        let app = try #require(section.appState)
        app.settings.thawBar.useThawBarOnNativeOverflow = false
        let script = RevealLockScript()
        let gate = RevealLockFixture.gate(script, RevealLockClock(), try #require(suites.make()))
        app.menuBarManager.revealGate = gate
        gate.attach(app.menuBarManager)
        #expect(show(section, on: screen, available: 400, nativeOverflow: true, origin: .gesture).isEmpty)
        #expect(show(section, on: screen, available: 10, nativeOverflow: true, origin: .gesture).isEmpty)
        #expect(controller.revealedSection == nil)
        #expect(gate.isLocked(.hidden))
        #expect(script.asked == 0)
    }

    @Test("Always Hidden ignores room, and a reveal forced inline never opens the Rebrab Bar")
    func alwaysHiddenAndForcedInline() async throws {
        let (always, _, _, screen) = try make(.alwaysHidden)
        #expect(show(always, on: screen, available: 40) == [.alwaysHidden])
        let (forced, forcedController, forcedHider, forcedScreen) = try make(.hidden)
        #expect(show(forced, on: forcedScreen, available: 10, nativeOverflow: true, forcingInline: true).isEmpty)
        #expect(forcedController.revealedSection == .hidden)
        await forcedController.applyNow()
        #expect(forcedHider.plans.last?.madeRoom.isEmpty == true, "a forced-inline reveal makes no room")
    }

    @Test("The decision: the display's setting stands, overflow needs a known fit with room, the rest is width")
    func decision() {
        typealias Section = MenuBarSection
        let fits = RevealFit(total: 78, freed: 54, available: 40)
        #expect(!Section.presentsInRebrabBar(fits, name: .hidden, forcingInline: false))
        #expect(!Section.presentsInRebrabBar(fits, name: .visible, forcingInline: false))
        #expect(Section.presentsInRebrabBar(fits, name: .alwaysHidden, forcingInline: false), "Always Hidden: no room")
        var preferred = fits
        preferred.prefersRebrabBar = true
        #expect(Section.presentsInRebrabBar(preferred, name: .hidden, forcingInline: false), "the display's own setting")
        #expect(!Section.presentsInRebrabBar(preferred, name: .hidden, forcingInline: true))
        var overflow = fits
        overflow.automaticRebrabBar = true
        #expect(!Section.presentsInRebrabBar(overflow, name: .hidden, forcingInline: false))
        overflow.available = nil
        #expect(Section.presentsInRebrabBar(overflow, name: .hidden, forcingInline: false))
        let cold = RevealFit(total: 78, freed: 54, available: nil, answer: .unknown)
        #expect(Section.presentsInRebrabBar(cold, name: .hidden, forcingInline: false), "a cold reveal still opens it")
        let fitsInForty = Section.overflowsWithRoom(name: .hidden, forcingInline: false, total: 78, freed: 54) { $0 > 40 }
        let forcedInForty = Section.overflowsWithRoom(name: .hidden, forcingInline: true, total: 78, freed: 54) { $0 > 40 }
        #expect(!fitsInForty && forcedInForty)
    }

    @Test("Notch overflow with items ejected opens the Rebrab Bar even where room would fit; a fit with room overrides only macOS's overflow")
    func notchOverflowStands() {
        typealias Section = MenuBarSection
        let notch = Section.forcesThawBarForNotchOverflow(overflowEnabled: true, hasEjectedItems: true)
        let noneEjected = Section.forcesThawBarForNotchOverflow(overflowEnabled: true, hasEjectedItems: false)
        #expect(Section.revealPrefersRebrabBar(displaySetting: false, notchOverflowForced: notch))
        #expect(Section.revealPrefersRebrabBar(displaySetting: true, notchOverflowForced: false))
        #expect(!Section.revealPrefersRebrabBar(displaySetting: false, notchOverflowForced: noneEjected))
        let fitsWithRoom = RevealFit(
            prefersRebrabBar: Section.revealPrefersRebrabBar(displaySetting: false, notchOverflowForced: notch),
            total: 78, freed: 54, available: 40
        )
        #expect(Section.presentsInRebrabBar(fitsWithRoom, name: .hidden, forcingInline: false), "notch overflow stands")
    }
}
