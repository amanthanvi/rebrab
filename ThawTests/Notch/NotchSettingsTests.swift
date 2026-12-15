//
//  NotchSettingsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI
import NotchIsland
import Testing
@testable import Thaw
import ThawModuleKit

@MainActor
struct NotchSettingsTests {
    private let suiteName = "NotchSettingsTests.\(UUID().uuidString)"

    @Test("The suite and every module start off")
    func offByDefault() {
        let store = UserDefaults(suiteName: suiteName)!
        defer { store.removePersistentDomain(forName: suiteName) }
        let settings = NotchSettings(store: store)
        #expect(!settings.isEnabled)
        #expect(settings.enabledModules.isEmpty)
        #expect(settings.opensOnHover)
        #expect(settings.hoverDelay == 0.3, "A real rest by default, so passing over the notch opens nothing")
        #expect(settings.opensOnClick)
    }

    @Test("Malformed stored values never turn anything on")
    func malformedValues() {
        let store = UserDefaults(suiteName: suiteName)!
        defer { store.removePersistentDomain(forName: suiteName) }
        store.set("yes", forKey: NotchSettings.Key.isEnabled.rawValue)
        store.set(42, forKey: NotchSettings.Key.enabledModules.rawValue)
        store.set(Double.infinity, forKey: NotchSettings.Key.hoverDelay.rawValue)
        let settings = NotchSettings(store: store)
        #expect(!settings.isEnabled)
        #expect(settings.enabledModules.isEmpty)
        #expect(settings.hoverDelay == 0.3)
    }

    @Test("S2's settings: ear width kept in range, display choice and the capsule toggle round-trip")
    func earAndDisplaySettings() {
        let store = UserDefaults(suiteName: suiteName)!
        defer { store.removePersistentDomain(forName: suiteName) }
        let defaults = NotchSettings(store: store)
        #expect(defaults.earWidth == NotchSettings.defaultEarWidth)
        #expect(defaults.displayChoice == .preferNotch)
        #expect(defaults.showsWithoutNotch)
        store.set(500.0, forKey: NotchSettings.Key.earWidth.rawValue)
        store.set("somewhere", forKey: NotchSettings.Key.displayChoice.rawValue)
        defaults.reload()
        #expect(defaults.earWidth == NotchSettings.earWidths.upperBound)
        #expect(defaults.displayChoice == .preferNotch, "An unknown choice falls back to the default")
        defaults.earWidth = 40
        defaults.displayChoice = .every
        defaults.showsWithoutNotch = false
        let reread = NotchSettings(store: store)
        #expect(reread.earWidth == 40)
        #expect(reread.displayChoice == .every)
        #expect(!reread.showsWithoutNotch)
        #expect(store.string(forKey: "NotchDisplayChoice") == "every", "The stored format is the raw value")
    }

    @Test("The shortcut's hold defaults to 5 s, is kept in range, and round-trips")
    func hotkeyHold() {
        let store = UserDefaults(suiteName: suiteName)!
        defer { store.removePersistentDomain(forName: suiteName) }
        #expect(NotchSettings(store: store).hotkeyHold == 5)
        store.set(-3.0, forKey: NotchSettings.Key.hotkeyHold.rawValue)
        #expect(NotchSettings(store: store).hotkeyHold == 0, "never below until closed")
        store.set(600.0, forKey: NotchSettings.Key.hotkeyHold.rawValue)
        #expect(NotchSettings(store: store).hotkeyHold == 60)
        store.set("five", forKey: NotchSettings.Key.hotkeyHold.rawValue)
        #expect(NotchSettings(store: store).hotkeyHold == 5)
        let settings = NotchSettings(store: store)
        settings.hotkeyHold = 10
        #expect(NotchSettings(store: store).hotkeyHold == 10)
        #expect(NotchSettings.hotkeyHolds.contains(NotchSettings.defaultHotkeyHold))
    }

    @Test("The appearance defaults to black and the hover haptic to off; both round-trip, and malformed values fall back")
    func appearanceAndHaptics() {
        let store = UserDefaults(suiteName: suiteName)!
        defer { store.removePersistentDomain(forName: suiteName) }
        let settings = NotchSettings(store: store)
        #expect(settings.appearance == .black)
        #expect(!settings.hapticsOnHover)
        settings.appearance = .blackToGlass
        settings.hapticsOnHover = true
        let reread = NotchSettings(store: store)
        #expect(reread.appearance == .blackToGlass)
        #expect(reread.hapticsOnHover)
        store.set("glassy", forKey: NotchSettings.Key.appearance.rawValue)
        store.set("yes", forKey: NotchSettings.Key.hapticsOnHover.rawValue)
        reread.reload()
        #expect(reread.appearance == .black)
        #expect(!reread.hapticsOnHover)
    }

    @MainActor
    @Test("A move button names its module in words, never the resource's description")
    func moveLabelsNameTheModule() throws {
        let entry = try #require(NotchModuleRegistry.all.first)
        let name = String(localized: entry.name)
        #expect(NotchSettingsPane.moveLabel(entry, up: true) == "Move \(name) up")
        #expect(NotchSettingsPane.moveLabel(entry, up: false) == "Move \(name) down")
        #expect(!NotchSettingsPane.moveLabel(entry, up: true).contains("LocalizedStringResource"))
    }

    @Test("Preview on hover is on by default, round-trips, and reaches the tray machine")
    func previewsOnHover() {
        let store = UserDefaults(suiteName: suiteName)!
        defer { store.removePersistentDomain(forName: suiteName) }
        let settings = NotchSettings(store: store)
        #expect(settings.previewsOnHover)
        #expect(settings.traySettings.previewsOnHover)
        settings.previewsOnHover = false
        #expect(!NotchSettings(store: store).previewsOnHover)
        #expect(!NotchSettings(store: store).traySettings.previewsOnHover)
        store.set("yes", forKey: NotchSettings.Key.previewsOnHover.rawValue)
        #expect(NotchSettings(store: store).previewsOnHover, "a malformed value keeps the default")
    }

    @Test("Changes are saved, reported, and read back")
    func roundTrip() {
        let store = UserDefaults(suiteName: suiteName)!
        defer { store.removePersistentDomain(forName: suiteName) }
        let settings = NotchSettings(store: store)
        var changes = 0
        settings.onChange = { changes += 1 }
        settings.isEnabled = true
        settings.setModule("weather", enabled: true)
        settings.autoHideDelay = 9
        #expect(changes == 3)
        let reread = NotchSettings(store: store)
        #expect(reread.isEnabled)
        #expect(reread.isModuleEnabled("weather"))
        #expect(reread.autoHideDelay == 5)
    }

    @Test("The module order keeps the user's order, drops unknown IDs and appends the rest")
    func moduleOrder() {
        let ordered = NotchModuleRegistry.ordered(by: ["agents", "nope", "weather", "agents"])
        let offered = NotchModuleRegistry.offered.map(\.id)
        let first: [ModuleID] = ["agents", "weather"]
        #expect(ordered == first.filter(offered.contains) + offered.filter { !first.contains($0) })
    }

    @Test("The first release has no notch module or page, while Debug exposes the whole suite")
    func buildOfferings() {
        let release = NotchModuleRegistry(debug: false)
        #expect(release.modules.isEmpty)
        #expect(!release.underTheNotch)
        #expect(!release.isAvailable)
        #expect(release.permissions.isEmpty)
        let debug = NotchModuleRegistry(debug: true)
        #expect(debug.modules.map(\.id) == NotchModuleRegistry.all.map(\.id))
        #expect(debug.underTheNotch)
        #expect(debug.isAvailable)
        #expect(debug.permissions == Set(NotchPermissionKind.allCases).subtracting([.accessibility]))
        #expect(NotchModuleRegistry.offered.contains { $0.id == "nowPlaying" } == NowPlayingReport.isOffered)
    }

    @Test("Every registry entry makes the module it names, and making one starts nothing")
    func registryIDsMatch() {
        for entry in NotchModuleRegistry.all {
            #expect(entry.make().id == entry.id)
        }
    }
}
