//
//  MenuBarStylingTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Testing
import ThawUI
@testable import Thaw

@MainActor
struct MenuBarStylingTests {
    @Test("The default bar draws nothing, including when the last shape was glass")
    func dormantShape() {
        var look = MenuBarAppearanceConfigurationV2.defaultConfiguration
        #expect(!look.menuBarFill().needsOverlay)
        look.staticConfiguration.tintKind = .glass
        look.staticConfiguration.tintGlassStyle = .edge
        #expect(!look.menuBarFill().needsOverlay)
        #expect(!look.menuBarFill().readsIconShade)
        #expect(look.resolvedThawBarAppearance.tintKind == .noTint)
        #expect(!look.resolvedThawBarAppearance.hasShadow)
        look.shapeKind = .full
        #expect(look.menuBarFill().needsOverlay)
        #expect(look.menuBarFill().readsIconShade)
        #expect(look.resolvedThawBarAppearance.tintKind == .glass)
        #expect(look.resolvedThawBarAppearance.hasShadow)
    }

    @Test("A rule, shadow or preview alone can request a surface")
    func previewAndDecorations() {
        var look = MenuBarAppearanceConfigurationV2.defaultConfiguration
        var preview = look.staticConfiguration
        preview.backgroundKind = .glass
        preview.backgroundGlassStyle = .sheer
        #expect(look.menuBarFill(preview: preview).needsOverlay)
        #expect(look.menuBarFill(preview: preview).readsIconShade)
        #expect(!look.menuBarFill().needsOverlay)
        look.staticConfiguration.backgroundHasShadow = true
        #expect(look.menuBarFill().needsOverlay)
        look.staticConfiguration.backgroundHasShadow = false
        look.staticConfiguration.backgroundHasBorder = true
        #expect(look.menuBarFill().needsOverlay)
    }

    @Test("Two displays use their own persistent or legacy Space keys, with no borrowed override")
    func displayLooks() {
        let base = MenuBarAppearanceConfigurationV2.defaultConfiguration
        var red = base
        red.staticConfiguration.backgroundKind = .solid
        var blue = base
        blue.shapeKind = .split
        let overrides = ["A": red, "7": blue]
        let lookup = MenuBarDisplayLooks(spaces: [1: 6, 2: 7], keys: [6: "A", 7: "B"])
        #expect(lookup.look(on: 1, base: base, overrides: overrides) == red)
        #expect(lookup.look(on: 2, base: base, overrides: overrides) == blue)
        #expect(lookup.look(on: 3, base: base, overrides: overrides) == base)
        #expect(lookup.look(on: 1, base: base, overrides: [:]) == base)
        #expect(lookup.previews(on: 1, active: 6, overrides: overrides))
        #expect(!lookup.previews(on: 2, active: 6, overrides: overrides))
        #expect(lookup.previews(on: 2, active: 6, overrides: [:]))
    }

    @Test("Per-Space edits follow the accent without changing the shared look")
    func accentOverride() {
        let manager = MenuBarAppearanceManager()
        manager.mirrorActiveSpace(id: 7, key: "B")
        var saved = manager.configuration
        saved.staticConfiguration.tintUsesAccentColor = true
        saved.staticConfiguration.tintColor = .black
        manager.adopt(configuration: manager.configuration, spaceOverrides: ["B": saved])
        #expect(manager.editedConfiguration.staticConfiguration.tintColor == MenuBarAppearanceManager.accentColor)
        #expect(!manager.configuration.staticConfiguration.tintUsesAccentColor)
    }

    @Test("The new clear finish is public glass, distinct from retired stored value 1")
    func clearFinish() throws {
        let finish = MenuBarGlassFinish(style: .clear, isTinted: false)
        #expect(finish.nsGlassStyle == .clear)
        #expect(!finish.usesTint && !finish.usesDarkFade && !finish.followsIconShade)
        #expect(finish.privateVariant == nil && !finish.usesShapeAwareSurface)
        #expect(MenuBarGlassStyle(storedRawValue: 1) == .regular)
        let data = try JSONEncoder().encode(finish.style)
        #expect(try JSONDecoder().decode(MenuBarGlassStyle.self, from: data) == .clear)
    }

    @Test("Full bars can round only the bottom, while older records keep four rounded corners")
    func lowerCorners() throws {
        let screen = try #require(NSScreen.screens.first)
        let old = Data(#"{"leadingEndCap":1,"trailingEndCap":1}"#.utf8)
        var info = try JSONDecoder().decode(MenuBarFullShapeInfo.self, from: old)
        #expect(!info.roundsBottomOnly)
        info.roundsBottomOnly = true
        let path = MenuBarShapePathBuilder.shapePath(in: CGRect(x: 0, y: 0, width: 800, height: 24), caps: info, screen: screen)
        #expect(path.contains(CGPoint(x: 2, y: 22)))
        #expect(!path.contains(CGPoint(x: 2, y: 2)))
        #expect(try JSONDecoder().decode(MenuBarFullShapeInfo.self, from: JSONEncoder().encode(info)) == info)
    }

    @Test("Matching and resetting preserve the secondary bar's custom look")
    func restoreIndependentBar() {
        var look = MenuBarAppearanceConfigurationV2.defaultConfiguration
        look.shapeKind = .full
        look.staticConfiguration.tintOpacity = 0.35
        look.setOwnBarLook(true)
        #expect(look.thawBarAppearance.tintOpacity == 0.35)
        look.thawBarAppearance.tintOpacity = 0.8
        look.setOwnBarLook(false)
        #expect(look.resolvedThawBarAppearance.tintOpacity == 0.35)
        look = look.resettingMenuBar()
        look.setOwnBarLook(true)
        #expect(look.resolvedThawBarAppearance.tintOpacity == 0.8)
        #expect(look.shapeKind == .noShape)
    }

    @Test("An existing spacer-only look keeps its cuts after upgrading")
    func savedSpacerPills() throws {
        let old = Data(#"{"shapeKind":2,"separatesPills":true}"#.utf8)
        var decoded = try JSONDecoder().decode(MenuBarAppearanceConfigurationV2.self, from: old)
        #expect(decoded.separatesPills && !decoded.separatesGroups)
        decoded.separatesGroups = true
        let data = try JSONEncoder().encode(decoded)
        #expect(try JSONDecoder().decode(MenuBarAppearanceConfigurationV2.self, from: data) == decoded)
        #expect(!decoded.applyingClassicLook().separatesGroups)
    }

    @Test("The icon popover stays on its own display and fits even on a short screen")
    func popoverPlacement() {
        let frame = CGRect(x: -1024, y: 0, width: 1024, height: 600)
        let anchor = AppearancePopoverPlacement(visible: frame, icon: CGRect(x: -40, y: 600, width: 24, height: 24))
        #expect(anchor.point == CGPoint(x: -28, y: 599))
        #expect(anchor.size(for: CGSize(width: 525, height: 920)).height < frame.height)
        let elsewhere = AppearancePopoverPlacement(visible: frame, icon: CGRect(x: 50, y: 600, width: 24, height: 24))
        #expect(elsewhere.point.x == frame.midX)
    }
}
