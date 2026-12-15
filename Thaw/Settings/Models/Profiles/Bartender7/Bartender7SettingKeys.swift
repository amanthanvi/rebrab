//
//  Bartender7SettingKeys.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Sorts the Bartender preference keys no reader consumed, so the report
/// names every setting that did not carry over and says why.
nonisolated enum Bartender7SettingKeys {
    /// Bartender's bookkeeping: window frames, caches, ledgers, migrations,
    /// licensing, onboarding and update state. None of it is a choice the
    /// person made, so none of it is reported.
    static let internalPrefixes = [
        "NSWindow Frame", "NSStatusItem ", "NSSplitView", "NSTableView", "NSToolbar", "NSNavPanel",
        "FRFeedbackReporter", "STP_", "SU", "Adjusted", "HaveConverted", "HaveCreated", "trial", "license",
        "onboarding", "notchbar_", "NotchBar.cached", "NotchBar.Onboarding", "notchbar.agentStatus.",
        "notchbar.beta_license.", "GoldenGateBartender6", "GoldenGateTriggerImport/", "TerminationReason",
        "com.surteesstudios.", "BartenderConfigSyncReplaced", "seen", "Rebrab.",
    ]

    static let internalKeys: Set<String> = [
        "GoldenGateAXOwnerFailureLedgerV1", "GoldenGateMoveFailureLedgerV1", "GoldenGateColdStartCatalogV1",
        "ImageIndex", "GoldenGateTahoeImageIndex", "com.bartender.windowmap.persistence", "AddedStandardMacOSPresetP2",
        "bartendersixmigration", "isNewUser", "indexing", "wdsAuthToken", "ResetPermissionCountKey",
        "BartenderSevenLastGrantedAccessSource", "GoldenGateProfileSchemaVersion", "SimpleLayoutModeInitialPositionsApplied",
        "topShelfHasCompletedSetup", "shouldShowSixOnboarding", "GoldenGateLogs", "GoldenGateDiagnosticReporting",
        "GoldenGateAutomaticMenuBarRefreshAttempts", "GoldenGateHasDismissedBundleVisibilityNotice",
        "TriggersWhoAppliedAProfileLast", "MenuBarColorChanged", "GoldenGateSelectedProfileID",
        "GoldenGateProfiles", "ProfileSettings", "GoldenGateHiddenItemOrderKeys", "GoldenGateAlwaysHiddenItemOrderKeys",
        "TriggerSettings", "GoldenGateTriggerDocument",
    ]

    /// Settings Bartender has and Rebrab can't take, with the area and reason.
    static let known: [String: (area: Bartender7ImportReport.Area, reason: Bartender7ImportReason)] = [
        "HideShownItemsWhen": (.behavior, .hideShownItems),
        "GoldenGateHideShownItemsWhenRevealingHidden": (.behavior, .hideShownItems),
        "HideShownItemsLeaveItemsToRightOfBartender": (.behavior, .hideShownItems),
        "HideItemsWhenShowingOthers": (.behavior, .rehideRule),
        "MouseExitDelay": (.behavior, .mouseExitDelay),
        "ReduceMenuItemSpacing": (.behavior, .spacingSteps),
        "SimpleLayoutModeEnabled": (.layout, .simpleLayoutMode),
        "GoldenGateHidingMode": (.compatibility, .hidingMode),
        "GoldenGateAllowsSystemItemHiding": (.compatibility, .systemItemHiding),
        "GoldenGateShowBehavior": (.behavior, .showPosition),
        "GoldenGateNewItemsPlacement": (.layout, .newItemsPlacement),
        "GoldenGateBarItemImageMode": (.other, .noEquivalent),
        "GoldenGateShowsBarItemImages": (.other, .noEquivalent),
        "GoldenGateShowsAppIconBadges": (.other, .noEquivalent),
        "GoldenGateDisableScreenRecording": (.other, .noEquivalent),
        "GoldenGateMenuBarIcon": (.styling, .iconChoices),
        "statusBarImageNamed": (.styling, .iconChoices),
        "DisableAllTriggers": (.triggers, .triggersOff),
        "DisableAllSHowForUpdates": (.behavior, .showOnChange),
        "SFUFollowDND": (.behavior, .showOnChange),
        "TemporaryMenuBarItemShowTime": (.behavior, .showOnChange),
        "BartenderConfigSyncEnabled": (.other, .cloudSync),
        "HideSecondaryMenuBarItems": (.behavior, .noEquivalent),
        "hideSecondaryMonitorItems": (.behavior, .noEquivalent),
        "bartenderAutoExtendsMenuBar": (.behavior, .noEquivalent),
        "BartenderHideMovingItemsNotification": (.other, .noEquivalent),
        "ReduceUpdateCheckFrequencyWhenOnBattery": (.other, .noEquivalent),
        "enablePermissionsTrick": (.other, .noEquivalent),
        "Gaps-RequireAltOrRightClickToShowGapPopup": (.spacers, .noEquivalent),
        "GoldenGateBartenderBarAutoEnablesForOverflow": (.bartenderBar, .overflowAlwaysUsesBar),
        "bartenderBar.autoEnablesForOverflow": (.bartenderBar, .overflowAlwaysUsesBar),
    ]

    static func isInternal(_ key: String) -> Bool {
        internalKeys.contains(key) || internalPrefixes.contains { key.hasPrefix($0) }
    }

    /// Where an unconsumed key belongs and why it did not carry over, or nil to stay quiet.
    static func classify(_ key: String) -> (area: Bartender7ImportReport.Area, reason: Bartender7ImportReason)? {
        if let known = known[key] {
            return known
        }
        if isInternal(key) {
            return nil
        }
        if key.hasPrefix("notchbar.") || key.hasPrefix("NotchBar.") || key.hasPrefix("topShelf") || key.hasPrefix("TopShelf") {
            return (.topShelf, .topShelf)
        }
        if key.localizedCaseInsensitiveContains("widget") {
            return (.widgets, .widgets)
        }
        if key.hasPrefix("GoldenGateBartenderBar") || key.hasPrefix("bartenderBar.") || key.hasPrefix("BartenderBar") {
            return (.bartenderBar, .barAppearance)
        }
        return (.other, .unrecognized)
    }
}
