//
//  Bartender7StylingTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Testing
import ThawUI
@testable import Thaw

@MainActor
struct Bartender7StylingTests {
    @Test("A rectangular style is drawn on a square-ended shape without replacing the user's background")
    func visibleSolid() throws {
        let style = #"{"A":{"menuBarStyling":{"backgroundColors":[{"color":[1,0,0,0.4]}],"shadow":true}}}"#
        var base = MenuBarAppearanceConfigurationV2.defaultConfiguration
        base.staticConfiguration.tintUsesAccentColor = true
        base.staticConfiguration.backgroundKind = .material
        let look = try imported(style, base: base)
        #expect(look.shapeKind == .full)
        #expect(!look.fullShapeInfo.hasRoundedShape)
        #expect(look.menuBarFill().tintKind == .solid)
        #expect(look.menuBarFill().tintOpacity == 0.4)
        #expect(!look.menuBarFill().tintUsesAccentColor)
        #expect(look.menuBarFill().hasShadow)
        #expect(look.menuBarFill().backgroundKind == .material)
    }

    @Test("An imported split gradient preserves the fade to clear and draws separate group and spacer pills")
    func gradientPills() throws {
        let style = """
        {"A":{"menuBarStyling":{"backgroundColors":[
        {"color":[0,0,1,0.4],"location":1},{"color":[1,0,0,0],"location":0},{"color":[0,1,0,0.8],"location":0.3}],
        "seperatePills":true}}}
        """
        let look = try imported(style)
        #expect(look.shapeKind == .split)
        #expect(look.separatesPills && look.separatesGroups)
        for fill in [look.staticConfiguration, look.lightModeConfiguration, look.darkModeConfiguration] {
            #expect(fill.tintKind == .gradient)
            #expect(fill.tintGradient.stops.map(\.location) == [0, 0.3, 1])
            #expect(fill.tintGradient.stops.map(\.color.alpha) == [0, 0.8, 0.4])
        }
    }

    @Test("Rounded imports honor the top-corner flag while an empty unstyled bar requests no panel")
    func shapePolicy() throws {
        let rounded = try imported(#"{"A":{"menuBarStyling":{"roundedMenuBar":true,"roundTopOfMenuBar":false}}}"#)
        #expect(rounded.shapeKind == .full)
        #expect(rounded.fullShapeInfo.roundsBottomOnly)
        let empty = try imported(#"{"A":{"menuBarStyling":{"backgroundColors":[{"color":[0,0,0,0]}]}}}"#)
        #expect(empty.shapeKind == .noShape)
        #expect(!empty.menuBarFill().needsOverlay)
    }

    @Test("An inactive-display request alone is reported without replacing the user's look")
    func inactiveDisplayReport() {
        let style = #"{"A":{"menuBarStyling":{"hiddenInactiveMenuBar":true}}}"#
        let read = Bartender7Styling.read(domain: ["MenuBarColoring-SpaceSettings": style])
        #expect(read.styling == nil)
        #expect(read.report.outcome(for: "hiddenInactiveMenuBar") == .notImported(reason: .inactiveDisplayItems))
    }

    @Test("An unsupported display choice on another Space leaves the supported color available")
    func inactiveDisplayAndColor() throws {
        let style = """
        {"A":{"menuBarStyling":{"backgroundColors":[{"color":[0,1,0,1]}],"defaultForNewSpace":true}},
        "B":{"menuBarStyling":{"hiddenInactiveMenuBar":true,"hideNotch":true}}}
        """
        let read = Bartender7Styling.read(domain: ["MenuBarColoring-SpaceSettings": style])
        #expect(try #require(read.styling).colors.first?.green == 1)
        #expect(read.report.outcome(for: "hiddenInactiveMenuBar") == .notImported(reason: .inactiveDisplayItems))
        #expect(read.report.outcome(for: "hideNotch") == .notImported(reason: .noEquivalent))
    }

    private func imported(
        _ style: String,
        base: MenuBarAppearanceConfigurationV2 = .defaultConfiguration
    ) throws -> MenuBarAppearanceConfigurationV2 {
        var report = Bartender7ImportReport()
        let read = Bartender7Styling.read(domain: ["MenuBarColoring-SpaceSettings": style])
        let value = try #require(read.styling)
        return value.appearance(over: base, report: &report)
    }
}
