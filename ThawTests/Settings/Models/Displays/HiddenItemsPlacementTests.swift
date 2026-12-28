//
//  HiddenItemsPlacementTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// Where hidden items open: what a new install gets, what an update leaves alone, and the one question between them.
@MainActor
@Suite("Where hidden items open", .serialized, .scratchDefaults)
struct HiddenItemsPlacementTests {
    private typealias Configuration = DisplayThawBarConfiguration
    private static let laptop = NewDisplayBarSeed.Screen(uuid: "LAPTOP", name: "Built-in", hasNotch: true)
    private static let studio = NewDisplayBarSeed.Screen(uuid: "STUDIO", name: "Studio", hasNotch: false)

    /// The settings 1.2.0 leaves behind: an entry for each display it saw, Bar off, and no template.
    private func updatedInstall(_ configurations: [String: Configuration] = ["LAPTOP": .defaultBeforeBar]) throws -> DisplaySettingsManager {
        try Defaults.set(JSONEncoder().encode(configurations), forKey: .displayThawBarConfigurations)
        return DisplaySettingsManager()
    }

    private func launch(_ manager: DisplaySettingsManager, screens: [NewDisplayBarSeed.Screen], app: AppState) {
        manager.connectedScreens = { screens }
        manager.performSetup(with: app)
    }

    @Test("A new install opens the Bar under the icon on every display, and later launches keep it")
    func newInstall() throws {
        let app = AppState()
        let first = DisplaySettingsManager()
        #expect(first.hiddenItemsPlacement == .bar)
        launch(first, screens: [Self.laptop], app: app)
        #expect(first.configuration(forUUID: "LAPTOP").useThawBar)
        #expect(first.configuration(forUUID: "LAPTOP").thawBarLocation == .thawIcon)

        let second = DisplaySettingsManager()
        #expect(second.globalConfiguration == .defaultConfiguration, "the stored template says this isn't an update")
        launch(second, screens: [Self.laptop, Self.studio], app: app)
        #expect(second.configuration(forUUID: "STUDIO").useThawBar)
        #expect(!second.owesPlacementQuestion)
    }

    @Test("An update turns the Bar on for nobody, a display plugged in later included")
    func updateChangesNothing() throws {
        let app = AppState()
        let manager = try updatedInstall()
        #expect(manager.globalConfiguration == .defaultBeforeBar)
        launch(manager, screens: [Self.laptop, Self.studio], app: app)
        #expect(!manager.configuration(forUUID: "LAPTOP").useThawBar)
        #expect(!manager.configuration(forUUID: "STUDIO").useThawBar)
        #expect(DisplaySettingsManager().globalConfiguration == .defaultBeforeBar)
    }

    @Test("Setup's answer reaches displays seeded after it, custom item spacing or not")
    func answerBeforeSeeding() throws {
        // The settings process stores the answer; the app's model was made before it.
        let app = AppState()
        let host = DisplaySettingsManager()
        DisplaySettingsManager().choosePlacement(.menuBar)
        launch(host, screens: [Self.laptop], app: app)
        #expect(!host.configuration(forUUID: "LAPTOP").useThawBar)
        #expect(host.hiddenItemsPlacement == .menuBar)
    }

    @Test("The question comes once: answering or closing it settles it")
    func askedOnce() throws {
        let manager = try updatedInstall()
        #expect(manager.owesPlacementQuestion)
        #expect(manager.suggestedPlacement == .bar)
        manager.noteAskedForPlacement()
        #expect(!manager.owesPlacementQuestion)
        #expect(manager.hiddenItemsPlacement == .menuBar, "closing it changes nothing")
        #expect(DisplaySettingsManager().suggestedPlacement == .menuBar, "a replayed tour starts on the choice in use")
    }

    @Test("Nobody who already chose is asked", arguments: [
        ["LAPTOP": DisplayThawBarConfiguration.defaultBeforeBar.withUseThawBar(true)],
        ["LAPTOP": .defaultBeforeBar.withUseThawBar(true), "STUDIO": .defaultBeforeBar],
        ["LAPTOP": .defaultBeforeBar.withAlwaysShowHiddenItems(true), "STUDIO": .defaultBeforeBar.withUseThawBar(true)],
    ])
    func notAsked(configurations: [String: DisplayThawBarConfiguration]) throws {
        #expect(try !updatedInstall(configurations).owesPlacementQuestion)
    }

    @Test("A launch that owes nothing settles it, so turning the Bar off later never brings the question up")
    func laterChangeAsksNothing() throws {
        let app = AppState()
        let displays = app.settings.displaySettings
        // As the Settings page turns it off, which answers no question.
        func turnBar(_ isOn: Bool) { displays.globalConfiguration = displays.globalConfiguration.withUseThawBar(isOn) }
        turnBar(false)
        #expect(displays.owesPlacementQuestion, "an unsettled install with the Bar off is asked")
        turnBar(true)
        app.openLaunchWindow(for: .none)
        turnBar(false)
        #expect(displays.hiddenItemsPlacement == .menuBar && !displays.owesPlacementQuestion)
    }

    @Test("The notch-only rule is a choice too")
    func notchRuleIsAChoice() throws {
        Defaults.set(true, forKey: .useThawBarOnlyOnNotchedDisplay)
        let manager = try updatedInstall()
        #expect(manager.hiddenItemsPlacement == nil)
        #expect(!manager.owesPlacementQuestion)
        #expect(manager.suggestedPlacement == nil)
    }

    @Test("The answer reaches every display and the template, and keeps the rest of their settings")
    func appliesEverywhere() throws {
        let tuned = Configuration.defaultBeforeBar.withThawBarLocation(.rightAligned).withItemSpacingOffset(-4)
        let shown = Configuration.defaultBeforeBar.withAlwaysShowHiddenItems(true)
        let manager = try updatedInstall(["LAPTOP": .defaultBeforeBar, "STUDIO": tuned, "WALL": shown])
        manager.choosePlacement(.bar)
        #expect(manager.configurations["LAPTOP"] == .defaultConfiguration)
        #expect(manager.configurations["STUDIO"] == tuned.withUseThawBar(true), "a place that was picked stays")
        #expect(manager.configurations["WALL"] == shown, "nothing opens where hidden items always show")
        #expect(manager.globalConfiguration == .defaultConfiguration)
        #expect(DisplaySettingsManager().hiddenItemsPlacement == .bar)

        manager.choosePlacement(.menuBar)
        #expect(manager.configurations["STUDIO"] == tuned)
        #expect(manager.hiddenItemsPlacement == .menuBar)
    }

    @Test("A reset goes back to the Bar and asks again")
    func reset() throws {
        let manager = try updatedInstall()
        manager.noteAskedForPlacement()
        manager.resetConfigurations()
        AppSettings.resetFirstRunState(in: Defaults.store)
        #expect(manager.hiddenItemsPlacement == .bar)
        #expect(!Defaults.bool(forKey: .hiddenItemsPlacementAsked))
    }

    @Test("A profile saved without a template keeps the Bar off for new displays")
    func olderProfile() throws {
        let profile = Profile(name: "Desk", content: Bartender7ProfileTemplate.defaultBase)
        var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(profile)) as? [String: Any])
        fields["globalDisplayConfiguration"] = nil
        let older = try JSONDecoder().decode(Profile.self, from: JSONSerialization.data(withJSONObject: fields))
        #expect(older.globalDisplayConfiguration == .defaultBeforeBar)
    }
}

/// Where the pointer has to rest for a hover to show hidden items.
@MainActor
@Suite("Hover area", .serialized, .scratchDefaults)
struct HoverRevealAreaTests {
    @Test("Empty menu bar space counts only when chosen, or when there is no icon to rest on")
    func emptySpace() {
        #expect(!HoverRevealArea.icon.includesEmptySpace(showsIcon: true))
        #expect(HoverRevealArea.icon.includesEmptySpace(showsIcon: false))
        #expect(HoverRevealArea.menuBar.includesEmptySpace(showsIcon: true))
    }

    @Test("An update keeps the whole menu bar for whoever hovers now, and turning hover on later starts with the icon")
    func migration() {
        for (hovers, area) in [(true, HoverRevealArea.menuBar), (false, .icon)] {
            Defaults.removeObject(forKey: .hoverArea)
            Defaults.set(hovers, forKey: .showOnHover)
            MigrationManager().migrateHoverArea(in: Defaults.store)
            Defaults.set(true, forKey: .showOnHover)
            MigrationManager().migrateHoverArea(in: Defaults.store)
            let settings = VisibilitySettings()
            settings.loadInitialState()
            #expect(settings.hoverArea == area, "hover was \(hovers ? "on" : "off")")
        }
    }

    @Test("Sync turning hover on in an older profile starts with the icon, and leaves an area the profile has")
    func syncedHover() throws {
        for (area, expected) in [(nil, HoverRevealArea.icon), (HoverRevealArea.menuBar, .menuBar)] {
            var general = GeneralSettingsSnapshot.defaults
            general.showOnHover = true
            let incoming = SyncPreferences(general: general, advanced: .defaults)
            var profile = Profile(name: "Desk", content: Bartender7ProfileTemplate.defaultBase)
            profile.generalSettings.showOnHover = false
            profile.generalSettings.hoverArea = area
            incoming.apply(to: &profile)
            // Saved and read again, as sync leaves it.
            let reloaded = try JSONDecoder().decode(Profile.self, from: JSONEncoder().encode(profile))
            #expect(reloaded.generalSettings.showOnHover && reloaded.generalSettings.hoverArea == expected)
        }
    }

    @Test("The question turns hover on for the icon, or offers to keep a wider hover to it")
    func question() {
        typealias Choice = HoverChoice
        let settings = VisibilitySettings()
        settings.hoverArea = .menuBar
        #expect(Choice.offered(isOn: false, area: .menuBar) == Choice(offer: .turnOn, isOn: false))
        Choice(offer: .turnOn, isOn: true).apply(to: settings)
        #expect(settings.showOnHover && settings.hoverArea == .icon)

        settings.hoverArea = .menuBar
        #expect(Choice.offered(isOn: true, area: .menuBar) == Choice(offer: .keepToIcon, isOn: false))
        Choice(offer: .keepToIcon, isOn: false).apply(to: settings)
        #expect(settings.showOnHover && settings.hoverArea == .menuBar, "unticked, nothing changes")
        Choice(offer: .keepToIcon, isOn: true).apply(to: settings)
        #expect(settings.showOnHover && settings.hoverArea == .icon)
    }

    @Test("The retired overflow switch is removed")
    func retiredSwitch() {
        Defaults.store.set(false, forKey: MigrationManager.overflowBarKey)
        MigrationManager().removeOverflowBarSwitch(from: Defaults.store)
        #expect(Defaults.store.object(forKey: MigrationManager.overflowBarKey) == nil)
    }
}
