//
//  MenuBarWallpaperColorMonitorTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Combine
import CoreGraphics
import Testing
@testable import Thaw

/// The colour monitor before setup, where nothing may be sampled.
@MainActor
@Suite("Wallpaper colour monitor before setup", .serialized, .scratchDefaults)
struct MenuBarWallpaperColorMonitorTests {
    @Test("Without an app state a refresh samples nothing")
    func refreshWithoutSetup() async {
        let monitor = MenuBarWallpaperColorMonitor()
        await monitor.updateAverageColorInfoAsync()
        monitor.stopSettingsPreviewRefresh()
        #expect(monitor.averageColorInfo == nil)
        #expect(monitor.averageColors.isEmpty)
        #expect(monitor.wallpaperPalettes.isEmpty)
    }

    @Test("Without an app state only the settings, Space, display and sleep observers install")
    func observersWithoutSetup() {
        let monitor = MenuBarWallpaperColorMonitor()
        var bag = Set<AnyCancellable>()
        monitor.observeSettingsWindowReference(into: &bag)
        #expect(bag.isEmpty)
        monitor.observeSamplingTriggers(into: &bag)
        #expect(bag.count == 4)
    }

    @Test("Removing a display evicts its strip, palette and freshness state")
    func disconnectedScreens() {
        let monitor = MenuBarWallpaperColorMonitor()
        let sample = MenuBarAverageColorInfo(color: .black, source: .menuBarWindow)
        let source = WallpaperPaletteRefreshPolicy.Source(
            wallpaperGeneration: 1, stripColor: .black, wallpaperBounds: .zero, isDarkAppearance: false
        )
        for id: CGDirectDisplayID in [1, 2] {
            monitor.publish(sample, for: id, isActiveDisplay: id == 1)
            monitor.publish(
                .init(palette: .init(swatches: []), state: .init(source: source, refreshedAt: .now)),
                for: id
            )
        }
        monitor.retainDisplays([1])
        #expect(Set(monitor.averageColors.keys) == [1])
        #expect(Set(monitor.wallpaperPalettes.keys) == [1])
        #expect(Set(monitor.paletteRefreshStates.keys) == [1])
        monitor.retainDisplays([])
        #expect(monitor.averageColors.isEmpty)
        #expect(monitor.wallpaperPalettes.isEmpty)
        #expect(monitor.paletteRefreshStates.isEmpty)
    }

    @Test("A nonadaptive display doesn't need a palette because another display uses an adaptive gradient")
    func displayDemand() {
        typealias Demand = MenuBarWallpaperColorMonitor.AdaptiveCaptureRequirements
        var gradient = MenuBarAppearancePartialConfiguration.defaultConfiguration
        gradient.tintKind = .adaptiveGradient
        let plain = Demand(configuration: .defaultConfiguration)
        let combined = Demand(displays: [plain, Demand(configuration: gradient)])
        #expect(combined.needsAverageColor && combined.needsPalette)
        #expect(!plain.needsPalette && !plain.needsAverageColor)
        #expect(!Demand(displays: []).isAdaptive)
    }

    @Test("The menu bar manager forwards the monitor's samples")
    func managerForwardsSamples() async {
        let manager = AppState().menuBarManager
        await manager.updateAverageColorInfoAsync()
        #expect(manager.averageColorInfo == manager.wallpaperColorMonitor.averageColorInfo)
        #expect(manager.averageColors == manager.wallpaperColorMonitor.averageColors)
        #expect(manager.wallpaperPalettes.isEmpty)
    }
}
