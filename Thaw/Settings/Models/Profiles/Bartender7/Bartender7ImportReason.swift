//
//  Bartender7ImportReason.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// All five importers use this set of reasons. The report lives only in the preview,
/// so a case can go straight to the sheet without a saved identifier or a migration.
nonisolated enum Bartender7ImportReason: CaseIterable {
    case topShelf
    case widgets
    case spacers
    case noEquivalent
    case supersededOverflow
    case unrecognized
    case unreadable
    case notInProfiles
    case unknownApp
    case ownItem
    case noStableName
    case perPresetApprovals
    case shortcutUnknown
    case shortcutUnreadable
    case triggerKind
    case duplicateTrigger
    case triggerProfile
    case triggerLimit
    case triggerShape
    case notRecognized
    case shortcutNotRecognized
    case notApplied
    case presetNotImported
    case shortcutTaken
    case supersededShortcut
    case hidingMode

    case displayTaken
    case inactiveDisplayItems
    case disconnectedDisplay
    case unspecifiedBar
    case replacedPreset
    case simpleLayoutPreset
    case noSavedLayout
    case defaultPlacement
    case duplicateItem
    case undersizedGroup
    case shortcutAfterSetup
    case setAfterSetup
    case invalidDisplays
    case hideShownItems
    case rehideRule
    case mouseExitDelay
    case spacingSteps
    case simpleLayoutMode
    case systemItemHiding
    case showPosition
    case itemPreviews
    case newItemsPlacement
    case iconChoices
    case triggersOff
    case showOnChange
    case cloudSync
    case barAppearance
    case unnamedShortcutItem
    case spaceStyle
    case unnamedTriggerItems

    case iceLayout
    case spacingRelaunchesApps
    case displayBarSettings

    case saneBarProfiles
    case saneBarSnapshot
    case unnamedVisibleItem
    case unnamedPinnedItem
    case hideOthersOff
    case appearanceOff
    case saneBarTriggers
    case dividerStyle
    case dockIcon
    case barContents
    case saneBarShortcuts
    case saneBarGroups
    case authentication
    case scripts

    static let triggerReview: LocalizedStringResource = "Imports as a disabled draft. Review it in Triggers before turning it on."
    static let powerReview: LocalizedStringResource = "Imports as a disabled draft. This rule matches when your Mac runs on battery power, at any charge level."
    static let wifiReview: LocalizedStringResource = "Imports as a disabled draft. This rule matches when Wi-Fi is on but disconnected from all networks."

    var localized: LocalizedStringResource {
        switch self {
        case .topShelf:
            NotchModuleRegistry.offersSuite
                ? "Top Shelf settings and shortcuts don’t carry over. Set up Rebrab’s notch features in Settings."
                : "Top Shelf settings and shortcuts don’t carry over."
        case .widgets: "This import skips widget flows and their actions. Review your widgets in Settings › Widgets."
        case .spacers: "Rebrab couldn’t place this gap or read its contents. Check the spacing in Settings › Layout › Spacers."
        case .noEquivalent: "Rebrab has no matching setting"
        case .supersededOverflow: "Bartender’s newer overflow setting takes precedence."
        case .unrecognized: "Rebrab does not recognize this Bartender setting"
        case .unreadable: "The value could not be read"
        case .notInProfiles: "Rebrab keeps this outside profiles; set it in Settings after importing"
        case .unknownApp: "No installed app matches this item's name, so Rebrab can't tell which app it belongs to"
        case .ownItem: "Bartender's own icon and anchors have no counterpart in Rebrab"
        case .noStableName: "Bartender names this item only by its position among its app's items; place it in Rebrab's Layout"
        case .perPresetApprovals: "Per-preset Allow in the Menu Bar switches are not imported; Rebrab derives per-app hiding from sections"
        case .shortcutUnknown: "Rebrab does not recognize this Bartender shortcut"
        case .shortcutUnreadable: "The shortcut could not be read or uses a key Rebrab can't register"
        case .triggerKind: "Rebrab couldn’t import this combination of conditions and actions. Set it up in Settings › Triggers."
        case .duplicateTrigger: "This trigger repeats another imported rule. Rebrab kept the first copy."
        case .triggerProfile: "Rebrab couldn’t match this preset switch to an imported profile and its restore setting. Set it up in Settings › Triggers."
        case .triggerLimit: "Rebrab brings in at most 50 triggers from one import; set this one up in Rebrab's Triggers"
        case .triggerShape: "This trigger has more items, or longer or stranger names, than Rebrab's Triggers accepts from an import; set it up in Rebrab's Triggers"
        case .notRecognized: "Rebrab does not recognize this setting"
        case .shortcutNotRecognized: "Rebrab does not recognize this shortcut"
        case .notApplied: "Read, but this import does not write it yet; set it in Rebrab's Settings"
        case .presetNotImported: "The preset this shortcut applies wasn't imported, so no profile carries it"
        case .shortcutTaken: "Rebrab or another imported shortcut already uses these keys."
        case .supersededShortcut: "A newer shortcut for this action replaces the earlier one."
        case .hidingMode: "Rebrab starts in Standard hiding; choose Per-app in Settings to match Compatibility mode"
        case .displayTaken: "A later profile in this import takes this display assignment."
        case .inactiveDisplayItems: "macOS shares the same status items across displays. Hiding them here would also hide them on the active display."
        case .disconnectedDisplay: "Rebrab keeps the saved Bar switch for displays whose notch state isn’t known"
        case .unspecifiedBar: "Rebrab keeps the saved Bar switches when the import doesn’t set whether to use the Bar"
        case .replacedPreset: "Bartender 7 replaced this older preset with its own presets, which were imported"
        case .simpleLayoutPreset: "Bartender is in Simple layout mode, which ignores presets"
        case .noSavedLayout: "Bartender has no saved layout to import"
        case .defaultPlacement: "Rebrab places new items by its own default"
        case .duplicateItem: "Rebrab keeps one position for each item and gives hidden positions priority."
        case .undersizedGroup: "Rebrab groups need at least two items it can name"
        case .shortcutAfterSetup: "Assign a shortcut to apply this profile in Settings › Profiles after setup."
        case .setAfterSetup: "To switch profiles automatically, choose a display or Space in Settings › Profiles after setup."
        case .invalidDisplays: "The saved display identifiers are missing, invalid or repeated."
        case .hideShownItems: "To make room for hidden items, choose “While Hidden is shown” in Settings › Layout."
        case .rehideRule: "Rebrab rehides by its own rule; choose it in Settings"
        case .mouseExitDelay: "This import skips Bartender’s delay after the pointer leaves the menu bar."
        case .spacingSteps: "Rebrab's spacing uses its own steps; choose it in Settings"
        case .simpleLayoutMode: "This import leaves Rebrab’s Simple Mode setting unchanged."
        case .systemItemHiding: "Rebrab decides which Apple items it can hide from the hiding method"
        case .showPosition: "To move clicked items temporarily, choose “Temporary position” in Settings › Rebrab Bar."
        case .itemPreviews: "Choose app icons or live previews in Settings › Layout › Overflow and previews. Screen Recording access stays unchanged."
        case .newItemsPlacement: "Rebrab reads where new items go from each preset instead"
        case .iconChoices: "Rebrab uses its own icon choices"
        case .triggersOff: "Imported triggers are off until reviewed anyway"
        case .showOnChange: "This import skips Bartender’s update alerts. Choose which icons to watch in Settings › Triggers."
        case .cloudSync: "Choose your own sync folder in Settings › Profiles › Sync between Macs."
        case .barAppearance: "Rebrab's bar has its own look and timing; set them in Settings"
        case .unnamedShortcutItem: "The shortcut's item could not be named"
        case .spaceStyle: "This import uses the style for new Spaces, or the first Space’s style if there’s no default."
        case .unnamedTriggerItems: "Rebrab couldn’t identify every item in this trigger. Choose the items in Settings › Triggers."
        case .iceLayout: "Ice does not save where items sit in its preferences; the profile keeps Rebrab's layout as it is"
        case .spacingRelaunchesApps: "Changing item spacing relaunches apps; set it in Rebrab's Settings"
        case .displayBarSettings: "Rebrab keeps per-display bar settings under this Mac's displays; set them in Settings"
        case .saneBarProfiles: "SaneBar's saved profiles hold their own copies of these settings; export them one at a time and import each"
        case .saneBarSnapshot: "SaneBar's snapshot holds pixel positions, which mean nothing to Rebrab"
        case .unnamedVisibleItem: "SaneBar names this item only by its app or position, so none of that app's items move to Hidden; place them in Rebrab's Layout"
        case .unnamedPinnedItem: "SaneBar pins this item to Always Hidden but names it only by its app or position, so that app's items stay where Rebrab has them; place them in Rebrab's Layout"
        case .hideOthersOff: "SaneBar only uses this list while Hide all other items is on"
        case .appearanceOff: "SaneBar has its menu bar appearance switched off"
        case .saneBarTriggers: "This import doesn't bring in SaneBar's triggers; set them up again in Rebrab's Triggers"
        case .dividerStyle: "Rebrab has its own section divider looks"
        case .dockIcon: "Rebrab keeps this in its own Settings"
        case .barContents: "Rebrab's bar has its own contents choice"
        case .saneBarShortcuts: "SaneBar's per-item shortcuts are keyed by its own item names"
        case .saneBarGroups: "SaneBar's groups hold whole apps; Rebrab's hold items"
        case .authentication: "This import leaves your reveal locks unchanged. Review them in Settings › Privacy."
        case .scripts: "Rebrab never imports scripts from another app"
        }
    }
}
