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
/// included, counts what room would free; macOS's overflow opens the Rebrab Bar unless a cached fit with room is known;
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
        forcingInline: Bool = false
    ) -> [MenuBarSection.Name] {
        let presented = Presented()
        let capacity = RevealCapacity(available: available, answer: .inactive, nativeOverflow: nativeOverflow)
        MenuBarSection.$capacityForTesting.withValue(capacity) {
            MenuBarSection.$rebrabBarForTesting.withValue({ presented.names.append($0) }) {
                section.show(forcingInline: forcingInline, on: screen, origin: .request)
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

    @Test("macOS's overflow opens the Rebrab Bar unless the reveal fits with room in the cached width")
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
