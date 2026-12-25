//
//  SettingsResetter.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import ThawUI

extension AppSettings {
    /// zoomDefaults holds the UI zoom, which @AppStorage keeps in the standard domain.
    /// Privacy's revocation runs once, before the first write of the reset; its result is checked once every group
    /// has run. Throws, before any write, when another approvals change is being made, and after the reset when
    /// Privacy's part can't be confirmed (`ResetUnconfirmed`).
    func resetAllSettingsToDefaults(
        zoomDefaults: UserDefaults = .standard,
        approvalGate: SettingsURIApprovalGate = .shared,
        deputyGrants: SettingsURIDeputyGrants = .shared
    ) throws {
        try resetAllSettingsToDefaults(
            zoomDefaults: zoomDefaults,
            approvals: ApprovalsSettingsLink.Context(gate: approvalGate, deputyGrants: deputyGrants)
        )
    }

    /// The section record isn't reset, so a swapped bar is traded back (no order write), then the swap cleared, once the
    /// reset and Privacy's check are done, whatever the check found. Without a running controller, or when it can't be
    /// traded back, the swap is kept rather than cleared. A reset refused before any write trades nothing.
    func resetAllSettingsToDefaults(zoomDefaults: UserDefaults = .standard, approvals: ApprovalsSettingsLink.Context) throws {
        let privacyCheck = try resetEverySetting(zoomDefaults: zoomDefaults, approvals: approvals)
        if let appState { Task { await appState.menuBarManager.tradeSwapBack(appState: appState) } }
        try privacyCheck.get()
    }

    /// Tools' Reset Settings: as resetAllSettingsToDefaults, waiting for the swapped bar's trade back so the page can say
    /// whether the swap was kept (wringer 01#3). Throws as it does; `ResetUnconfirmed` after the trade back.
    func resetAllSettingsTradingSwapBack(
        zoomDefaults: UserDefaults = .standard,
        approvalGate: SettingsURIApprovalGate = .shared,
        deputyGrants: SettingsURIDeputyGrants = .shared
    ) async throws -> SwapBackResult {
        try await resetAllSettingsTradingSwapBack(
            zoomDefaults: zoomDefaults,
            approvals: ApprovalsSettingsLink.Context(gate: approvalGate, deputyGrants: deputyGrants)
        )
    }

    func resetAllSettingsTradingSwapBack(zoomDefaults: UserDefaults = .standard, approvals: ApprovalsSettingsLink.Context) async throws -> SwapBackResult {
        let privacyCheck = try resetEverySetting(zoomDefaults: zoomDefaults, approvals: approvals)
        var swap = SwapBackResult.done
        if let appState { swap = await appState.menuBarManager.tradeSwapBack(appState: appState) }
        try privacyCheck.get()
        return swap
    }

    /// Every group, with Privacy's revocation before the first write (throwing there, having written nothing) and its
    /// check after the last, returned rather than thrown so the swap is traded back either way. The approvals slot is
    /// given back before the trade back waits for its lane.
    private func resetEverySetting(zoomDefaults: UserDefaults, approvals: ApprovalsSettingsLink.Context) throws -> Result<Void, any Error> {
        // Checkpoint only the allowed preferences before revocation. Failure leaves the grants alone.
        try SettingsBackups.before(.beforeReset, settings: self)
        let privacyReset = try beginApprovalsReset(approvals)
        // Gives the approvals slot back if the reset ever leaves before `finish`, which disarms it.
        defer { privacyReset?.releaseIfUnfinished() }
        appState?.profileSync.disconnect()
        Defaults.removeObject(forKey: .profileSync)
        resetGeneral(zoomDefaults: zoomDefaults)
        resetLayout()
        resetVisibility()
        resetThawBar()
        resetScreenCorners()
        resetSpaces()
        resetPrivacy()
        resetTools()
        resetWidgets()
        resetHotkeys()
        resetDisplay()
        resetAppearance()
        if privacyReset != nil { resetAllowedAppKeys(approvals) }
        Self.resetNotch(in: Defaults.store)
        Self.resetFirstRunState(in: Defaults.store)
        FirstRunHintStore.shared.reset()
        appState?.imageCache.clearAll()
        appState?.imageCache.diskStore.removeCacheFiles()
        // A reset rewinds the layout context, so recorded edits could write a
        // pre-reset order back over it.
        appState?.layoutUndo.removeAllActions()
        // Not a setting, but a learned verdict about the user's other apps.
        // A reset is the one moment they explicitly ask for a clean slate,
        // and it is the only way to clear a record from the UI.
        appState?.itemManager.failureLedger.removeAll()
        if let appState {
            let spaces = appState.spaceDirectory.spaces
            Task { await appState.spaceMenuBarKeeper.resetAll(spaces: spaces) }
        }
        return Result { if let privacyReset { try privacyReset.finish(privacy) } }
    }

    func resetAppearance() {
        // appearanceManager lives on AppState, so the reset goes through it.
        appState?.appearanceManager.configuration = Defaults.DefaultValue.menuBarAppearanceConfigurationV2
        // A Space's own look wins over the base one, so it has to go as well.
        appState?.appearanceManager.removeAllSpaceOverrides()
    }

    func resetGeneral(zoomDefaults: UserDefaults = .standard) {
        zoomDefaults.removeObject(forKey: AppUIZoom.defaultsKey)
        general.showNotifications = Defaults.DefaultValue.showNotifications
        general.showThawIcon = Defaults.DefaultValue.showThawIcon
        general.thawIcon = Defaults.DefaultValue.thawIcon
        general.lastCustomThawIcon = nil
        general.customThawIconIsTemplate = Defaults.DefaultValue.customThawIconIsTemplate
        general.simpleMode = Defaults.DefaultValue.simpleMode
        general.simpleModeShowsPreview = Defaults.DefaultValue.simpleModeShowsPreview
        general.showDockIconWithSettings = Defaults.DefaultValue.showDockIconWithSettings
        general.showSettingDescriptions = Defaults.DefaultValue.showSettingDescriptions
        general.settingsAppearance = .system
        general.hideApplicationMenus = Defaults.DefaultValue.hideApplicationMenus
        general.enableSecondaryContextMenu = Defaults.DefaultValue.enableSecondaryContextMenu
        general.enableDesktopMenuHiding = Defaults.DefaultValue.enableDesktopMenuHiding
        Defaults.set(Defaults.DefaultValue.confirmProfileSwitches, forKey: .confirmProfileSwitches)
    }

    func resetLayout() {
        layout.showAppIconsInLayout = Defaults.DefaultValue.showAppIconsInLayout
        layout.requireOptionForSpacerEdit = Defaults.DefaultValue.requireOptionForSpacerEdit
        layout.enableAlwaysHiddenSection = Defaults.DefaultValue.enableAlwaysHiddenSection
        layout.showAllSectionsOnUserDrag = Defaults.DefaultValue.showAllSectionsOnUserDrag
        layout.revealRoom = .off
        layout.newAppArrival = Defaults.DefaultValue.newAppArrival
        // No question waits after a reset (MB-SEC-042): the kept ones go, and the running prompt's too.
        ArrivalInbox().save(to: Defaults.store)
        appState?.menuBarManager.newIconFollower.triage.clear()
        appState?.itemManager.updateNewItemsPlacement(section: .hidden, arrangedViews: [])
        layout.sectionDividerStyle = Defaults.DefaultValue.sectionDividerStyle
        layout.customSectionDividerImage = nil
        layout.customSectionDividerIsTemplate = Defaults.DefaultValue.customSectionDividerIsTemplate
        layout.menuBarArrangementMode = Defaults.DefaultValue.menuBarArrangementMode
        layout.iconRefreshInterval = Defaults.DefaultValue.iconRefreshInterval
        layout.menuBarOrderFulfillmentTimeout = Defaults.DefaultValue.menuBarOrderFulfillmentTimeout
        layout.enableMenuBarItemOverflow = Defaults.DefaultValue.enableMenuBarItemOverflow
        layout.makeRoomForOverflow = Defaults.DefaultValue.makeRoomForOverflow
        layout.enableExperimentalOverflowPrevention = Defaults.DefaultValue.enableExperimentalOverflowPrevention
        layout.alwaysUseAppIconForMenuBarItems = Defaults.DefaultValue.alwaysUseAppIconForMenuBarItems
        layout.enablePerAppAppleItems = Defaults.DefaultValue.enablePerAppAppleItems
        layout.enableStandardAppleItems = Defaults.DefaultValue.enableStandardAppleItems
        layout.enableNativeAppHiding = Defaults.DefaultValue.enableNativeAppHiding
        layout.enableModuleStandIns = Defaults.DefaultValue.enableModuleStandIns
        layout.skippedModuleStandIns = Set(Defaults.DefaultValue.skippedModuleStandIns)
        layout.enableTimeMachineTakeover = Defaults.DefaultValue.enableTimeMachineTakeover
        layout.enableTimerTakeover = Defaults.DefaultValue.enableTimerTakeover
        layout.enableTextInputTakeover = Defaults.DefaultValue.enableTextInputTakeover
    }

    func resetVisibility() {
        visibility.showOnClick = Defaults.DefaultValue.showOnClick
        visibility.showOnHover = Defaults.DefaultValue.showOnHover
        visibility.hoverArea = Defaults.DefaultValue.hoverArea
        visibility.showOnScroll = Defaults.DefaultValue.showOnScroll
        visibility.autoRehide = Defaults.DefaultValue.autoRehide
        visibility.rehideStrategy = Defaults.DefaultValue.rehideStrategy
        visibility.rehideInterval = Defaults.DefaultValue.rehideInterval
        visibility.tempShowInterval = Defaults.DefaultValue.tempShowInterval
        visibility.showOnHoverDelay = Defaults.DefaultValue.showOnHoverDelay
        visibility.tooltipDelay = Defaults.DefaultValue.tooltipDelay
        visibility.showMenuBarTooltips = Defaults.DefaultValue.showMenuBarTooltips
        visibility.autoZenWhileSharingScreen = Defaults.DefaultValue.autoZenWhileSharingScreen
        visibility.zenKeepsControls = Defaults.DefaultValue.zenKeepsControls
        visibility.zenClearsPerApp = Defaults.DefaultValue.zenClearsPerApp
        visibility.zenHidesControlIcon = Defaults.DefaultValue.zenHidesControlIcon
        visibility.enableMenuBarItemDescenders = Defaults.DefaultValue.enableMenuBarItemDescenders
        visibility.enableSwapBar = Defaults.DefaultValue.enableSwapBar
        visibility.swapOnThawIconClick = Defaults.DefaultValue.swapOnThawIconClick
        visibility.showAlwaysHiddenOnIconDoubleClick = Defaults.DefaultValue.showAlwaysHiddenOnIconDoubleClick
        visibility.enableRecordingWatch = Defaults.DefaultValue.enableRecordingWatch
        visibility.zenModeWhileRecording = Defaults.DefaultValue.zenModeWhileRecording
        visibility.recordingWatchScreen = Defaults.DefaultValue.recordingWatchScreen
        visibility.recordingWatchPlacement = Defaults.DefaultValue.recordingWatchPlacement
        visibility.menuBarSearchPresentation = Defaults.DefaultValue.menuBarSearchPresentation
        visibility.menuBarSearchPlacement = Defaults.DefaultValue.menuBarSearchPlacement
        Defaults.removeObject(forKey: .menuBarSearchSavedPosition)
        Defaults.set(Defaults.DefaultValue.showSearchShortcutBar, forKey: .showSearchShortcutBar)
        Defaults.set(Defaults.DefaultValue.rememberSearchQuery, forKey: .rememberSearchQuery)
    }

    func resetWidgets() {
        widgets.enableControlItemPanel = Defaults.DefaultValue.enableControlItemPanel
        // Reset puts the one switch that lets a widget go online back off.
        widgets.widgetsNetworkAccess = false
        // The model's own write is skipped when it already reads off, so the saved value is cleared too.
        Defaults.store.removeObject(forKey: WidgetsSettings.networkAccessKey)
    }

    func resetThawBar() {
        thawBar.lockThawBarPosition = Defaults.DefaultValue.lockThawBarPosition
        thawBar.openHiddenItemsInMenuBar = Defaults.DefaultValue.openHiddenItemsInMenuBar
        thawBar.temporaryItemPlacement = Defaults.DefaultValue.temporaryItemPlacement
        thawBar.showAppIconsInThawBar = Defaults.DefaultValue.showAppIconsInThawBar
        thawBar.guardMovingItemClicks = Defaults.DefaultValue.guardMovingItemClicks
        thawBar.useThawBar = Defaults.DefaultValue.useThawBar
        thawBar.useThawBarOnlyOnNotchedDisplay = Defaults.DefaultValue.useThawBarOnlyOnNotchedDisplay
        thawBar.thawBarLocation = Defaults.DefaultValue.thawBarLocation
        thawBar.thawBarLocationOnHotkey = Defaults.DefaultValue.thawBarLocationOnHotkey
    }

    func resetScreenCorners() {
        appearance.roundScreenCorners = Defaults.DefaultValue.roundScreenCorners
        appearance.screenCornerRadius = Defaults.DefaultValue.screenCornerRadius
    }

    func resetSpaces() {
        spaces.showSpaceIndicator = Defaults.DefaultValue.showSpaceIndicator
    }

    func resetPrivacy() {
        UpdateCenter.reset(in: Defaults.store)
        Defaults.removeObject(forKey: .disableNotificationCenterBridge)
        appState?.hidEventManager.notificationCenterPreferenceChanged()
        privacy.fetchReleaseNotes = Defaults.DefaultValue.fetchReleaseNotes
        privacy.showReleaseNotesAfterUpdate = Defaults.DefaultValue.showReleaseNotesAfterUpdate
    }

    /// Stop the tray and all of its modules, including those running in the other process.
    static func resetNotch(in store: UserDefaults) {
        NotchSettings.reset(in: store)
    }

    /// Turns rebrab:// links off and forgets every app allowed to send them, with its own revocation first.
    /// Built-in partners such as Floe keep working, as on a fresh install.
    func resetAllowedApps(
        gate: SettingsURIApprovalGate = .shared,
        deputyGrants: SettingsURIDeputyGrants = .shared,
        remove: (Defaults.Key) -> Void = { Defaults.removeObject(forKey: $0) }
    ) throws {
        try resetAllowedApps(approvals: ApprovalsSettingsLink.Context(gate: gate, deputyGrants: deputyGrants), remove: remove)
    }

    static let allowedAppKeys: [Defaults.Key] = [
        .settingsURIWhitelist,
        .settingsURISigningIdentities,
        .settingsURICodeHashes,
    ]

    /// What makes Thaw show its welcome and What's New again. Update consent
    /// and first-launch setup stay, so a reset never re-runs setup or re-asks about updates.
    static let firstRunKeys = [
        Defaults.Key.hasSeenOnboarding.rawValue,
        Defaults.Key.onboardingVersion.rawValue,
        Defaults.Key.hiddenItemsPlacementAsked.rawValue,
        Defaults.Key.lastWhatsNewVersion.rawValue,
    ]

    /// Brings back the welcome screens and What's New, and the TipKit tips at the next launch.
    static func resetFirstRunState(in defaults: UserDefaults) {
        for key in firstRunKeys {
            defaults.removeObject(forKey: key)
        }
        defaults.set(true, forKey: FeatureTips.resetAtNextLaunchKey)
    }

    func resetTools() {
        tools.enableDiagnosticLogging = Defaults.DefaultValue.enableDiagnosticLogging
        tools.diagnosticLogMaxSizeMB = Defaults.DefaultValue.diagnosticLogMaxSizeMB
        tools.diagnosticLogRetentionDays = Defaults.DefaultValue.diagnosticLogRetentionDays
        tools.diagnosticLogRotationInterval = Defaults.DefaultValue.diagnosticLogRotationInterval
    }

    func resetHotkeys() {
        Defaults.set(Defaults.DefaultValue.hotkeys, forKey: .hotkeys)
        for hotkey in hotkeys.hotkeys {
            hotkey.keyCombination = nil
        }
        HotkeyBindingStore.items.setRawBindings([:])
        HotkeyBindingStore.notch.setRawBindings([:])
        guard let appState else { return }
        for hotkey in appState.menuBarManager.itemHotkeys.values where hotkey.keyCombination != nil {
            hotkey.keyCombination = nil
        }
        appState.menuBarManager.rebuildItemHotkeys(with: appState)
        for hotkey in appState.notchSuite.hotkeys.values where hotkey.keyCombination != nil {
            hotkey.keyCombination = nil
        }
    }

    func resetDisplay() {
        displaySettings.resetConfigurations()
        displaySettings.wideDisplayRule.isEnabled = Defaults.DefaultValue.showEveryItemOnWideDisplays
        displaySettings.wideDisplayRule.minimumWidth = Defaults.DefaultValue.wideDisplayMinimumWidth
    }
}
