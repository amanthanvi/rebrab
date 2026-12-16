//
//  MenuBarSurfaceModeTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import Testing
@testable import Thaw

@MainActor
struct MenuBarSurfaceModeTests {
    @Test("Each surface follows its own choice across a save, including the independent Bar")
    func independentSurfaces() throws {
        var look = MenuBarAppearanceConfigurationV2.defaultConfiguration
        look.shapeKind = .full
        look.staticConfiguration.backgroundKind = .material
        look.staticConfiguration.tintKind = .glass
        look.staticConfiguration.backgroundMode = .dark
        look.staticConfiguration.tintMode = .menuBarIcons
        look.setOwnBarLook(true)
        look.thawBarAppearance.backgroundMode = .light
        look.thawBarAppearance.tintMode = .system
        let data = try JSONEncoder().encode(look)
        var read = try JSONDecoder().decode(MenuBarAppearanceConfigurationV2.self, from: data)
        #expect(read == look)
        #expect(read.resolvedThawBarAppearance.backgroundMode == .light)
        #expect(read.resolvedThawBarAppearance.tintMode == .system)
        read.setOwnBarLook(false)
        #expect(read.resolvedThawBarAppearance.backgroundMode == .dark)
        #expect(read.resolvedThawBarAppearance.tintMode == .menuBarIcons)
    }

    @Test("Unspecified and unfamiliar choices preserve the finish's behavior and the rest of the look")
    func legacyModes() throws {
        let data = Data(#"{"backgroundKind":5,"tintGlassStyle":5,"backgroundMode":"future","tintMode":87,"tintKind":3}"#.utf8)
        var fill = try JSONDecoder().decode(MenuBarAppearancePartialConfiguration.self, from: data)
        #expect(fill.tintKind == .glass)
        #expect(fill.backgroundKind == .material)
        #expect(fill.effectiveBackgroundMode == .system)
        #expect(fill.effectiveTintMode == .menuBarIcons)
        fill.tintKind = .material
        #expect(fill.effectiveTintMode == .system)
        fill.tintMode = .light
        fill.tintKind = .glass
        #expect(fill.effectiveTintMode == .light)
    }

    @Test("Only the existing icon-reading finishes can schedule a capture")
    func noExtraCaptures() {
        var fill = MenuBarAppearancePartialConfiguration.defaultConfiguration
        fill.backgroundKind = .material
        fill.tintKind = .glass
        fill.backgroundMode = .menuBarIcons
        fill.tintMode = .menuBarIcons
        #expect(fill.matchesIcons && !fill.readsIconShade)
        fill.tintGlassStyle = .edge
        #expect(fill.readsIconShade)
        fill.tintMode = .system
        #expect(!fill.readsIconShade)
        fill.backgroundKind = .none
        #expect(!fill.matchesIcons)
    }

    @Test("Actual icons outrank the estimate, with system appearance when both are missing")
    func chooseAppearance() {
        let mode = MenuBarSurfaceMode.menuBarIcons
        #expect(mode.scheme(iconShade: .light, sample: .white) == .dark)
        #expect(mode.scheme(iconShade: .dark, sample: .black) == .light)
        #expect(mode.scheme(iconShade: nil, sample: .white) == .light)
        #expect(mode.scheme(iconShade: nil, sample: .black) == .dark)
        #expect(mode.scheme(iconShade: nil, sample: nil) == nil)
        #expect(MenuBarSurfaceMode.light.scheme(iconShade: .light, sample: .black) == .light)
        #expect(MenuBarSurfaceMode.dark.scheme(iconShade: .dark, sample: .white) == .dark)
        #expect(MenuBarSurfaceMode.system.scheme(iconShade: .dark, sample: .white) == nil)
    }

    @Test("Forced glass and material appearances carry through to Bar text")
    func foreground() {
        var look = MenuBarAppearanceConfigurationV2.defaultConfiguration
        look.shapeKind = .full
        look.staticConfiguration.backgroundKind = .material
        look.staticConfiguration.backgroundMode = .dark
        look.staticConfiguration.tintKind = .noTint
        func ink() -> Color {
            ThawBarAppearanceForeground.resolve(
                appearance: look.resolvedThawBarAppearance,
                sampledInfo: .init(color: .white, source: .menuBarWindow),
                adaptiveInfo: nil,
                palette: nil,
                screen: nil
            )
        }
        #expect(ink() == .white)
        look.staticConfiguration.tintKind = .glass
        look.staticConfiguration.tintMode = .light
        #expect(ink() == .black)
    }

    @Test("Readings are display-local and cannot outlive newer observations, screens or consent")
    func staleIconShades() throws {
        var allowed = true
        let shades = MenuBarIconShades(accepts: { _ in allowed })
        let older = try #require(shades.start(on: 3))
        let newer = try #require(shades.start(on: 3))
        newer(.dark)
        older(.light)
        #expect(shades[3] == .dark)
        #expect(shades[4] == nil)
        let disconnected = try #require(shades.start(on: 3))
        shades.invalidate()
        disconnected(.dark)
        #expect(shades[3] == nil)
        let revoked = try #require(shades.start(on: 4))
        allowed = false
        revoked(.light)
        #expect(shades[4] == nil)
        #expect(shades.start(on: 4) == nil)
    }

    @Test("Search for a separate surface appearance leads to the Bar's Look tab")
    func barSearch() throws {
        let result = try #require(SearchIndex.entries.first { $0.id == "appearance.barLook" })
        #expect(result.pane == .thawBar)
        #expect(result.sectionText.flatMap(ThawBarTab.init(section:)) == .look)
        #expect(result.keywords.contains("match menu bar icons"))
    }

    @Test("Switching back to system mode clears the AppKit override")
    func clearsOverride() {
        let view = MenuBarMaterialSurface.makeVisualEffectView()
        view.appearance = MenuBarSurfaceMode.appearance(.dark)
        #expect(view.appearance?.name == .darkAqua)
        view.appearance = MenuBarSurfaceMode.appearance(.light)
        #expect(view.appearance?.name == .aqua)
        view.appearance = MenuBarSurfaceMode.appearance(MenuBarSurfaceMode.system.scheme(iconShade: .light, sample: .black))
        #expect(view.appearance == nil)
    }
}
