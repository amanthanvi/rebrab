//
//  SettingsResetterTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import Thaw
import ThawUI

@MainActor
@Suite("Resetting every setting", .serialized, .scratchDefaults)
struct SettingsResetterTests {
    private let suites = ScratchSuites(prefix: "SettingsResetterTests")

    @Test("Reset brings back the welcome and What's New, asks TipKit to clear at the next launch, and keeps setup and update consent")
    func resetFirstRunState() throws {
        let defaults = try #require(suites.make())
        defaults.set(true, forKey: Defaults.Key.hasSeenOnboarding.rawValue)
        defaults.set(3, forKey: Defaults.Key.onboardingVersion.rawValue)
        defaults.set("3.0.0", forKey: Defaults.Key.lastWhatsNewVersion.rawValue)
        defaults.set(true, forKey: Defaults.Key.hasCompletedFirstLaunch.rawValue)
        defaults.set(true, forKey: Defaults.Key.hasSeenUpdateConsent.rawValue)

        AppSettings.resetFirstRunState(in: defaults)

        for key in AppSettings.firstRunKeys {
            #expect(defaults.object(forKey: key) == nil, "\(key) survived the reset")
        }
        #expect(defaults.bool(forKey: FeatureTips.resetAtNextLaunchKey))
        #expect(defaults.bool(forKey: Defaults.Key.hasCompletedFirstLaunch.rawValue), "setup does not run again")
        #expect(defaults.bool(forKey: Defaults.Key.hasSeenUpdateConsent.rawValue), "a reset preserves legacy update consent")
    }

    @Test("Reset turns rebrab:// off and forgets every allowed app")
    func resetAllowedApps() throws {
        Defaults.set(["com.example.app"], forKey: .settingsURIWhitelist)
        Defaults.set(["com.example.app": "TEAM"], forKey: .settingsURISigningIdentities)
        Defaults.set(["com.example.app": "HASH"], forKey: .settingsURICodeHashes)
        Defaults.set(false, forKey: .settingsURIEnabled)
        let settings = AppSettings()
        // The default can change before the Privacy pane reloads. Reset must turn it off anyway.
        Defaults.set(true, forKey: .settingsURIEnabled)
        #expect(!settings.privacy.isSettingsURIEnabled)

        try settings.resetAllowedApps()

        #expect(!settings.privacy.isSettingsURIEnabled)
        #expect(!Defaults.bool(forKey: .settingsURIEnabled))
        #expect(Defaults.stringArray(forKey: .settingsURIWhitelist) == nil)
        #expect(Defaults.store.object(forKey: Defaults.Key.settingsURISigningIdentities.rawValue) == nil)
        #expect(Defaults.store.object(forKey: Defaults.Key.settingsURICodeHashes.rawValue) == nil)
        #expect(settings.privacy.whitelistedApps.isEmpty)
    }

    @Test("Reset ends live sender and Intent grants on the issuing store")
    func resetAllowedAppsRevokesLiveMenuBarAccess() throws {
        let settings = AppSettings()
        let grants = SettingsURIDeputyGrants()
        let gate = SettingsURIApprovalGateTests.gate(SettingsURIApprovalGateTests.Clock())
        let sender = SettingsURISender(bundleIdentifier: "com.example.reset", teamIdentifier: "TEAMA00001", codeHash: nil)
        SettingsURIHandler.addToWhitelist(bundleId: sender.bundleIdentifier, teamIdentifier: sender.teamIdentifier)
        grants.give(sender, .press)
        grants.giveIntents(.read)
        let deputy = DeputyAdmission(grants: grants, epoch: grants.epoch)
        #expect(deputy.isStillValid())
        gate.dialogWillShow()
        gate.dialogDidEnd(.deny, sender: sender)

        var removed: [Defaults.Key] = []
        try settings.resetAllowedApps(gate: gate, deputyGrants: grants, remove: { key in
            #expect(grants.epoch == 1)
            #expect(!deputy.isStillValid())
            #expect(!grants.allows(sender, .press) && !grants.allowsIntents(.read))
            #expect(gate.refusalsInARow == 0)
            removed.append(key)
            Defaults.removeObject(forKey: key)
        })

        #expect(removed == [.settingsURIWhitelist, .settingsURISigningIdentities, .settingsURICodeHashes])
        #expect(SettingsURIHandler.getWhitelist().isEmpty)
    }

    @Test("Detached Settings cannot reset the app's approvals or grants directly")
    func detachedResetDoesNotClearApprovals() throws {
        let gate = SettingsURIApprovalGateTests.gate(SettingsURIApprovalGateTests.Clock())
        let grants = SettingsURIDeputyGrants()
        let sender = SettingsURISender(bundleIdentifier: "com.example.reset", teamIdentifier: "TEAMA00001", codeHash: nil)
        Defaults.set(true, forKey: .settingsURIEnabled)
        SettingsURIHandler.addToWhitelist(bundleId: sender.bundleIdentifier, teamIdentifier: sender.teamIdentifier)
        let stored = ApprovalsSettingsLink.StoredApprovals.read()
        let settings = AppSettings(privacy: PrivacySettings(isDetached: true))
        grants.give(sender, .press)
        grants.giveIntents(.read)
        gate.dialogWillShow()
        gate.dialogDidEnd(.deny, sender: sender)

        try settings.resetAllowedApps(gate: gate, deputyGrants: grants)

        // The stored switch is untouched, and a detached model shows no switch until the app reports one (#414).
        #expect(Defaults.bool(forKey: .settingsURIEnabled) && !settings.privacy.hasSwitchProjection)
        #expect(ApprovalsSettingsLink.StoredApprovals.read() == stored)
        #expect(grants.epoch == 0 && grants.allows(sender, .press) && grants.allowsIntents(.read))
        #expect(gate.refusalsInARow == 1 && gate.cooldownCount == 1)
    }

    @Test("Reset turns every notch module's network switch off, not only Weather's")
    func resetTurnsEveryNotchNetworkSwitchOff() throws {
        let defaults = try #require(suites.make())
        defaults.set(["weather", "laterModule"], forKey: NotchNetworkAccess.allowedModulesKey)
        #expect(NotchNetworkAccess.isAllowed("weather", store: defaults))
        #expect(NotchNetworkAccess.isAllowed("laterModule", store: defaults))

        AppSettings.resetNotch(in: defaults)

        #expect(!NotchNetworkAccess.isAllowed("weather", store: defaults))
        #expect(!NotchNetworkAccess.isAllowed("laterModule", store: defaults))
        #expect(defaults.object(forKey: NotchNetworkAccess.allowedModulesKey) == nil)
    }

    @Test("Reset Rebrab includes the notch modules' network switches")
    func resetAllIncludesNotchNetwork() throws {
        let zoom = try #require(suites.make())
        Defaults.store.set(["weather", "laterModule"], forKey: NotchNetworkAccess.allowedModulesKey)

        try AppSettings().resetAllSettingsToDefaults(zoomDefaults: zoom)

        #expect(Defaults.store.object(forKey: NotchNetworkAccess.allowedModulesKey) == nil)
        #expect(!NotchNetworkAccess.isAllowed("weather"))
    }

    @Test("Resetting the appearance also forgets every per-Space look")
    func resetAppearanceClearsSpaceOverrides() {
        let appState = AppState()
        let settings = appState.settings
        settings.performSetup(with: appState)
        let appearance = appState.appearanceManager
        appearance.saveOverrideForActiveSpace()
        #expect(!appearance.spaceOverrides.isEmpty)

        settings.resetAppearance()

        #expect(appearance.spaceOverrides.isEmpty)
        #expect(appearance.configuration == Defaults.DefaultValue.menuBarAppearanceConfigurationV2)
    }

    @Test("Reset brings every first-run hint back")
    func resetHints() {
        var stored = [FirstRunHint.allCases.first.map(\.rawValue) ?? ""]
        let store = FirstRunHintStore(read: { stored }, write: { stored = $0 }, onFirstHide: {})
        #expect(!store.dismissed.isEmpty)
        store.reset()
        #expect(store.dismissed.isEmpty)
        #expect(stored.isEmpty)
    }

    @Test("Resetting General puts back every default and forgets the UI zoom")
    func resetGeneral() throws {
        let zoom = try #require(suites.make())
        zoom.set(150, forKey: AppUIZoom.defaultsKey)
        let settings = AppSettings()
        let general = settings.general
        general.showThawIcon = !Defaults.DefaultValue.showThawIcon
        general.simpleMode = !Defaults.DefaultValue.simpleMode
        general.showSettingDescriptions = !Defaults.DefaultValue.showSettingDescriptions
        general.settingsAppearance = .black
        general.hideApplicationMenus = !Defaults.DefaultValue.hideApplicationMenus

        settings.resetGeneral(zoomDefaults: zoom)

        #expect(zoom.object(forKey: AppUIZoom.defaultsKey) == nil)
        #expect(general.showThawIcon == Defaults.DefaultValue.showThawIcon)
        #expect(general.simpleMode == Defaults.DefaultValue.simpleMode)
        #expect(general.showSettingDescriptions == Defaults.DefaultValue.showSettingDescriptions)
        #expect(general.settingsAppearance == .system)
        #expect(general.hideApplicationMenus == Defaults.DefaultValue.hideApplicationMenus)
        #expect(general.lastCustomThawIcon == nil)
    }

    @Test("Resetting Visibility, Rebrab Bar and screen corners puts back their defaults")
    func resetVisibilityThawBarAndCorners() {
        let settings = AppSettings()
        settings.thawBar.lockThawBarPosition = !Defaults.DefaultValue.lockThawBarPosition
        settings.appearance.screenCornerRadius = Defaults.DefaultValue.screenCornerRadius + 3
        settings.visibility.showOnHover = !Defaults.DefaultValue.showOnHover
        settings.visibility.autoRehide = !Defaults.DefaultValue.autoRehide
        settings.visibility.rehideStrategy = Defaults.DefaultValue.rehideStrategy == .timed ? .smart : .timed
        settings.visibility.rehideInterval = Defaults.DefaultValue.rehideInterval + 7
        settings.visibility.recordingWatchPlacement = .leading

        settings.resetVisibility()
        settings.resetThawBar()
        settings.resetScreenCorners()

        #expect(settings.thawBar.lockThawBarPosition == Defaults.DefaultValue.lockThawBarPosition)
        #expect(settings.appearance.screenCornerRadius == Defaults.DefaultValue.screenCornerRadius)
        #expect(settings.visibility.showOnHover == Defaults.DefaultValue.showOnHover)
        #expect(settings.visibility.autoRehide == Defaults.DefaultValue.autoRehide)
        #expect(settings.visibility.rehideStrategy == Defaults.DefaultValue.rehideStrategy)
        #expect(settings.visibility.rehideInterval == Defaults.DefaultValue.rehideInterval)
        #expect(settings.visibility.recordingWatchPlacement == Defaults.DefaultValue.recordingWatchPlacement)
        #expect(!Defaults.bool(forKey: .rememberSearchQuery))
    }

    @Test("Resetting Widgets puts the control item panel switch back")
    func resetWidgets() {
        let settings = AppSettings()
        settings.widgets.enableControlItemPanel = !Defaults.DefaultValue.enableControlItemPanel

        settings.resetWidgets()

        #expect(settings.widgets.enableControlItemPanel == Defaults.DefaultValue.enableControlItemPanel)
    }

    @Test("Resetting Widgets turns the web request switch off, in the model and in the saved defaults the module reads")
    func resetWidgetsNetworkSwitch() {
        let settings = AppSettings()
        settings.widgets.widgetsNetworkAccess = true
        #expect(Defaults.store.bool(forKey: "WidgetsNetworkAccess"))
        // The saved value is also cleared when the model already reads off, as after a relaunch with the key set.
        settings.widgets.widgetsNetworkAccess = false
        Defaults.store.set(true, forKey: "WidgetsNetworkAccess")

        settings.resetWidgets()

        #expect(!settings.widgets.widgetsNetworkAccess)
        #expect(Defaults.store.object(forKey: "WidgetsNetworkAccess") == nil)
    }

    @Test("Reset clears registered and saved shortcuts and prunes quit-app rows")
    func resetItemAndNotchHotkeys() throws {
        let appState = AppState()
        let settings = appState.settings
        settings.performSetup(with: appState)
        let itemID = "com.example:quit"
        let itemCombination = KeyCombination(key: KeyCode(rawValue: 0x6A), modifiers: [.command, .option, .control, .shift])
        let notchCombination = KeyCombination(key: KeyCode(rawValue: 0x6B), modifiers: [.command, .option, .control, .shift])
        let notchID = "suite.openTray"
        try HotkeyBindingStore.items.set(itemCombination, for: itemID)
        try HotkeyBindingStore.notch.set(notchCombination, for: notchID)
        appState.menuBarManager.rebuildItemHotkeys(with: appState)
        let item = try #require(appState.menuBarManager.itemHotkeys[itemID])
        let notch = Hotkey(action: .notchModuleAction, keyCombination: notchCombination)
        notch.performSetup(with: appState)
        defer {
            item.disable()
            notch.disable()
        }
        try #require(item.isEnabled)
        try #require(notch.isEnabled)
        appState.notchSuite.hotkeys[notchID] = notch

        settings.resetHotkeys()

        #expect(HotkeyBindingStore.items.rawBindings().isEmpty)
        #expect(HotkeyBindingStore.notch.rawBindings().isEmpty)
        #expect(appState.menuBarManager.itemHotkeys[itemID] == nil)
        #expect(!item.isEnabled)
        #expect(!notch.isEnabled)
        #expect(notch.keyCombination == nil)
    }

    @Test("Reset explains the cleared shortcuts and when spacing takes effect")
    func resetDisclosure() {
        let text = String(localized: MaintenanceToolAction.resetSettings.confirmationMessage)
        #expect(text.contains("Item and notch shortcuts are cleared."))
        #expect(text.contains("spacing takes effect when apps relaunch."))
    }

    @Test("Resetting everything reaches every page, Hotkeys and Display together")
    func resetAll() throws {
        let zoom = try #require(suites.make())
        zoom.set(80, forKey: AppUIZoom.defaultsKey)
        Defaults.set(["toggleHidden": Data([1])], forKey: .hotkeys)
        Defaults.set(true, forKey: .rememberSearchQuery)
        let settings = AppSettings()
        settings.visibility.showOnHover = !Defaults.DefaultValue.showOnHover
        settings.visibility.tooltipDelay = 9
        settings.visibility.recordingWatchPlacement = .trailing
        settings.widgets.enableControlItemPanel = !Defaults.DefaultValue.enableControlItemPanel
        settings.privacy.showReleaseNotesAfterUpdate = !Defaults.DefaultValue.showReleaseNotesAfterUpdate
        settings.displaySettings.confirmSpacingRelaunch = !Defaults.DefaultValue.confirmSpacingRelaunch

        try settings.resetAllSettingsToDefaults(zoomDefaults: zoom)

        #expect(zoom.object(forKey: AppUIZoom.defaultsKey) == nil)
        #expect(settings.visibility.showOnHover == Defaults.DefaultValue.showOnHover)
        #expect(settings.visibility.tooltipDelay == Defaults.DefaultValue.tooltipDelay)
        #expect(settings.visibility.recordingWatchPlacement == Defaults.DefaultValue.recordingWatchPlacement)
        #expect(settings.widgets.enableControlItemPanel == Defaults.DefaultValue.enableControlItemPanel)
        #expect(settings.privacy.showReleaseNotesAfterUpdate == Defaults.DefaultValue.showReleaseNotesAfterUpdate)
        #expect(settings.displaySettings.confirmSpacingRelaunch == Defaults.DefaultValue.confirmSpacingRelaunch)
        #expect(!Defaults.bool(forKey: .rememberSearchQuery))
        #expect((Defaults.dictionary(forKey: .hotkeys) ?? [:]).isEmpty)
    }

    @Test("Reset All Settings forgets app approvals and ends Menu Bar Access")
    func resetAllRevokesLiveMenuBarAccess() throws {
        Defaults.set(true, forKey: .settingsURIEnabled)
        let sender = SettingsURISender(bundleIdentifier: "com.example.approved", teamIdentifier: "TEAMA00001", codeHash: nil)
        SettingsURIHandler.addToWhitelist(bundleId: sender.bundleIdentifier, teamIdentifier: sender.teamIdentifier)
        let gate = SettingsURIApprovalGateTests.gate(SettingsURIApprovalGateTests.Clock())
        let grants = SettingsURIDeputyGrants()
        grants.give(sender, .press)
        grants.giveIntents(.read)
        gate.dialogWillShow()
        gate.dialogDidEnd(.deny, sender: sender)
        let settings = AppSettings()
        #expect(settings.privacy.isSettingsURIEnabled)

        try settings.resetAllSettingsToDefaults(zoomDefaults: Defaults.store, approvalGate: gate, deputyGrants: grants)

        #expect(!settings.privacy.isSettingsURIEnabled && !Defaults.bool(forKey: .settingsURIEnabled))
        #expect(ApprovalsSettingsLink.StoredApprovals.read() == .init(members: [], teams: [:], hashes: [:]))
        #expect(grants.epoch == 1 && !grants.allows(sender, .press) && !grants.allowsIntents(.read))
        #expect(gate.refusalsInARow == 0 && gate.cooldownCount == 0)
    }
}
