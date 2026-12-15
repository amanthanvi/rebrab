//
//  MenuBarMaterialTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import Foundation
import Testing
@testable import Thaw

@Suite("Menu bar material, classic look and separate pills setting")
struct MenuBarMaterialTests {
    // MARK: Thickness

    @Test("The five thickness levels keep their stored raw values")
    func thicknessRawValues() {
        #expect(MenuBarMaterialThickness.allCases.map(\.rawValue) == [0, 1, 2, 3, 4])
        #expect(MenuBarMaterialThickness.allCases == [.ultraThin, .thin, .regular, .thick, .ultraThick])
    }

    @Test("The thickness levels frost in order: one material, each level more opaque than the last")
    func thicknessLevelsAreInOrder() {
        let materials = Set(MenuBarMaterialThickness.allCases.map(\.visualEffectMaterial.rawValue))
        #expect(materials.count == 1)
        let opacities = MenuBarMaterialThickness.allCases.map(\.effectOpacity)
        #expect(zip(opacities, opacities.dropFirst()).allSatisfy { $0 < $1 })
        #expect(opacities.allSatisfy { $0 > 0 && $0 <= 1 })
        #expect(MenuBarMaterialThickness.ultraThick.effectOpacity == 1)
    }

    @Test("Under Reduce Transparency every level is drawn opaque")
    func reduceTransparencyIsOpaque() {
        #expect(MenuBarMaterialThickness.allCases.allSatisfy { $0.effectOpacity(reducingTransparency: true) == 1 })
        #expect(MenuBarMaterialThickness.ultraThin.effectOpacity(reducingTransparency: false) == MenuBarMaterialThickness.ultraThin.effectOpacity)
    }

    @Test("A surface applied again after Reduce Transparency changes takes the new opacity")
    @MainActor
    func surfaceFollowsReduceTransparency() {
        let view = MenuBarMaterialSurface.makeVisualEffectView()
        // The view stores its alpha at float precision, so compare within a small tolerance.
        MenuBarMaterialSurface.apply(.ultraThin, to: view, reducingTransparency: true)
        #expect(abs(Double(view.alphaValue) - 1) < 0.001)
        MenuBarMaterialSurface.apply(.ultraThin, to: view, reducingTransparency: false)
        #expect(abs(Double(view.alphaValue) - MenuBarMaterialThickness.ultraThin.effectOpacity) < 0.001)
        #expect(view.alphaValue < 0.9)
    }

    @Test("Surfaces hear at once when macOS's display accessibility options change")
    @MainActor
    func displayOptionsChangesSend() {
        final class Count { var value = 0 }
        let count = Count()
        let subscription = MenuBarMaterialSurface.displayOptionsChanges.sink { count.value += 1 }
        defer { subscription.cancel() }
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: NSWorkspace.shared)
        #expect(count.value == 1)
    }

    @Test("The classic look frosts at full opacity, as the bar did before")
    func classicLookIsOpaqueFrost() {
        #expect(MenuBarAppearancePartialConfiguration.classicLook.backgroundMaterialThickness.effectOpacity == 1)
    }

    @Test("A raw value outside the levels reads as the default rather than failing")
    func unknownThicknessReadsAsDefault() throws {
        let decoded = try JSONDecoder().decode([MenuBarMaterialThickness].self, from: Data("[3, 99, -1]".utf8))
        #expect(decoded == [.thick, .default, .default])
    }

    // MARK: Fills

    @Test("Material is stored as background kind 5 and tint kind 6")
    func kindRawValues() {
        #expect(MenuBarBackgroundKind.material.rawValue == 5)
        #expect(MenuBarBackgroundKind.allCases.map(\.rawValue) == [0, 1, 2, 3, 4, 5])
        #expect(MenuBarTintKind.material.rawValue == 6)
    }

    @Test("Material fills and their thickness survive a round trip")
    func materialRoundTrip() throws {
        var configuration = MenuBarAppearanceConfigurationV2.defaultConfiguration
        configuration.staticConfiguration.backgroundKind = .material
        configuration.staticConfiguration.backgroundMaterialThickness = .ultraThick
        configuration.staticConfiguration.tintKind = .material
        configuration.staticConfiguration.tintMaterialThickness = .ultraThin
        let decoded = try JSONDecoder().decode(MenuBarAppearanceConfigurationV2.self, from: JSONEncoder().encode(configuration))
        #expect(decoded == configuration)
    }

    @Test("A look saved before materials existed reads with the default thickness and no separate pills")
    func olderLookReads() throws {
        let encoded = try JSONEncoder().encode(MenuBarAppearanceConfigurationV2.defaultConfiguration)
        var object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "separatesPills")
        for mode in ["staticConfiguration", "lightModeConfiguration", "darkModeConfiguration"] {
            var partial = try #require(object[mode] as? [String: Any])
            partial.removeValue(forKey: "backgroundMaterialThickness")
            partial.removeValue(forKey: "tintMaterialThickness")
            object[mode] = partial
        }
        let decoded = try JSONDecoder().decode(
            MenuBarAppearanceConfigurationV2.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
        #expect(decoded == .defaultConfiguration)
        #expect(!decoded.separatesPills)
        #expect(decoded.staticConfiguration.backgroundMaterialThickness == .default)
    }

    // MARK: Classic look

    @Test("The classic look is a whole-width frosted bar with no shape, tint, border or shadow")
    func classicLookShape() {
        var configuration = MenuBarAppearanceConfigurationV2.defaultConfiguration
        configuration.shapeKind = .split
        configuration.separatesPills = true
        configuration.isInset = false
        configuration.staticConfiguration.tintKind = .solid
        configuration.staticConfiguration.hasBorder = true

        let classic = configuration.applyingClassicLook()

        #expect(classic.isClassicLook)
        #expect(classic.shapeKind == .noShape)
        #expect(!classic.separatesPills)
        for partial in [classic.staticConfiguration, classic.lightModeConfiguration, classic.darkModeConfiguration] {
            #expect(partial.backgroundKind == .material)
            #expect(partial.tintKind == .noTint)
            #expect(!partial.hasBorder && !partial.hasShadow && !partial.backgroundHasBorder && !partial.backgroundHasShadow)
        }
    }

    @Test("Applying the classic look leaves unrelated settings alone")
    func classicLookKeepsTheRest() {
        var configuration = MenuBarAppearanceConfigurationV2.defaultConfiguration
        configuration.isInset = false
        configuration.isDynamic = true
        configuration.leftMargin = 7
        configuration.thawBarAppearance.overridesMenuBar = true

        let classic = configuration.applyingClassicLook()

        #expect(!classic.isInset)
        #expect(classic.isDynamic)
        #expect(classic.leftMargin == 7)
        #expect(classic.thawBarAppearance == configuration.thawBarAppearance)
    }

    @Test("The default look is not the classic look, and the classic look is applied once")
    func classicLookDetection() {
        #expect(!MenuBarAppearanceConfigurationV2.defaultConfiguration.isClassicLook)
        let classic = MenuBarAppearanceConfigurationV2.defaultConfiguration.applyingClassicLook()
        #expect(classic.applyingClassicLook() == classic)
        var edited = classic
        edited.staticConfiguration.backgroundMaterialThickness = .thick
        #expect(!edited.isClassicLook)
    }
}
