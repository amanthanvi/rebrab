//
//  Bartender7Fixtures.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import Thaw

/// Synthetic Bartender 7.2.1 preferences.
///
/// The shapes follow a real 7.2.1 preferences file and the field names in the
/// 7.2.1 binary; every value is made up. Third-party apps are com.example
/// placeholders, and nothing personal (locations, networks, calendars,
/// clipboard, license data) appears.
enum Bartender7Fixtures {
    /// The placeholder apps the fixtures use, standing in for the installed apps a real import is given.
    static let knownApps: Set<String> = ["com.example.monitor", "com.example.notes", "com.example.chat"]

    static func makeImport(
        domain: [String: Any],
        compatibilityBackups: [Data] = [],
        environment: Bartender7Importer.Environment = .init()
    ) throws -> Bartender7Import {
        var environment = environment
        environment.knownBundleIDs.formUnion(knownApps)
        return try Bartender7Importer.makeImport(domain: domain, compatibilityBackups: compatibilityBackups, environment: environment)
    }

    static func json(_ text: String) -> Data {
        Data(text.utf8)
    }

    /// A Simple layout mode setup, as 7.2.1 writes it when the person never
    /// made a macOS 27 preset: the layout lives in the older ProfileSettings shape.
    static func simpleLayoutDomain() -> [String: Any] {
        [
            "SimpleLayoutModeEnabled": true,
            "GoldenGateProfileSchemaVersion": 1,
            "UseBartenderBar": true,
            "BartenderBarOnlyOnNotchScreens": false,
            "MouseExitDelay": 0.4,
            "GoldenGateHidingMode": "standard",
            "HideShownItemsWhen": 2,
            "launchAtLogin.isEnabled": true,
            "wdsAuthToken": "SYNTHETIC-TOKEN-NOT-REAL",
            "NotchBar.cachedLatitude": 12.5,
            "NSWindow Frame Bartender Preferences": "0 0 800 600 0 0 1440 900 ",
            "topShelfEnabled": false,
            "notchbar.trayEnabled": true,
            "notchbar.trayLeadingWidget": "music",
            "notchbar.calendarEnabled": false,
            "ProfileSettings": [
                "activeProfile": [
                    "name": "Profile",
                    "description": "",
                    "isSpecial": true,
                    "Show": [
                        "com.surteesstudios.Bartender-setapp-statusItem",
                        "com.apple.controlcenter-FocusModes",
                        "com.apple.controlcenter-Battery",
                        "com.apple.controlcenter-WiFi",
                    ],
                    "Hide": [
                        "com.example.monitor-MeterA",
                        "com.example.my-app-Item-0",
                        "com.surteesstudios.Bartender-setapp-special.SubItem-G1",
                        "com.surteesstudios.Bartender-setapp-special.GapItem-1",
                        "special.AllOtherItems",
                        "com.apple.systemuiserver-TimeMachine.TMMenuExtraHost",
                    ],
                    "AlwaysHide": ["com.example.monitor-Charge"],
                    "GapItemWidths": ["com.surteesstudios.Bartender-setapp-special.GapItem-1": 20],
                    "GapItemLabels": [String: Any](),
                    "subItemItems": [
                        "com.surteesstudios.Bartender-setapp-special.SubItem-G1": [
                            "com.example.monitor-MeterB",
                            "com.example.monitor-MeterC",
                        ],
                    ],
                    "subItemTitles": ["com.surteesstudios.Bartender-setapp-special.SubItem-G1": "Monitors"],
                    "subItemIcons": json("{}"),
                    "BartenderBarStyling": json("null"),
                    "leaveAlwaysHiddenItems": false,
                    "icon": Data([0x4D, 0x4D, 0x00, 0x2A]),
                    "iconIsTemplate": true,
                ] as [String: Any],
            ] as [String: Any],
            "TriggerSettings": legacyTriggers(),
            "MenuBarColoring-SpaceSettings": json(transparentSpaces),
            "GoldenGateColdStartCatalogV1": json(coldStartCatalog),
        ]
    }

    /// Bartender's three default triggers, all switched off, plus an app trigger.
    static func legacyTriggers() -> [String: Any] {
        [
            "Battery1": [
                "name": "Battery on half charge",
                "isActive": false,
                "type": ["Battery"],
                "triggerSpecificDict": ["Battery-percentage": 50.0, "Battery-When": "OnBatteryPower"],
                "menuBarItemsToActivate": ["com.apple.controlcenter-Battery": "Battery"],
            ] as [String: Any],
            "WiFi1": [
                "name": "Wi-Fi gone",
                "isActive": false,
                "type": ["WiFi"],
                "triggerSpecificDict": ["ShowOn": "AllDisconnected"],
                "menuBarItemsToActivate": ["com.apple.controlcenter-WiFi": "Wi-Fi"],
            ] as [String: Any],
            "App1": [
                "name": "Show Sound while Music runs",
                "isActive": true,
                "type": ["App"],
                "triggerSpecificDict": ["App-BundleID": "com.apple.Music", "App-When": "Running"],
                "menuBarItemsToActivate": ["com.apple.controlcenter-Sound": "Sound"],
            ] as [String: Any],
            "Preset1": [
                "name": "Work preset at nine",
                "type": ["Time"],
                "profileToActivate": "Work",
            ] as [String: Any],
        ]
    }

    static let transparentSpaces = """
    {
      "11111111-1111-1111-1111-111111111111": {
        "spaceID": "11111111-1111-1111-1111-111111111111", "spaceNumber": 1, "displayNumber": 1,
        "screenName": "Built-in Display", "isNotched": true,
        "menuBarStyling": {"backgroundColors": [{"color": [0, 0, 0, 0], "location": 0}], "borderColor": [0, 0, 0, 0],
          "borderThickness": 0, "roundedCorners": 0, "shadow": false, "seperatePills": false, "hideNotch": false,
          "hiddenInactiveMenuBar": false, "roundedMenuBar": false, "roundTopOfMenuBar": false, "defaultForNewSpace": false}
      }
    }
    """

    static let coldStartCatalog = """
    {"schemaVersion": 1, "platformSignature": "Version 27.2",
     "catalog": {"records": [
       {"bundleIdentifiers": ["com.example.my-app"], "stableIdentity": "slot:com.example.my-app:com.example.my-app:1",
        "identityKeys": ["slot:com.example.my-app:com.example.my-app:1"], "lastSeenAt": 800000000}
     ]}}
    """

    /// Two macOS 27 presets in GoldenGateProfiles, the second one selected.
    static func presetDomain() -> [String: Any] {
        [
            "GoldenGateProfileSchemaVersion": 1,
            "GoldenGateSelectedProfileID": "B0000000-0000-0000-0000-000000000002",
            "GoldenGateProfiles": json(presets),
            "ProfileSettings": ["activeProfile": ["name": "Profile", "Show": [String](), "Hide": ["com.apple.controlcenter-WiFi"]]],
            "KeyboardShortcuts_golden-gate-profile-B0000000-0000-0000-0000-000000000002": #"{"carbonKeyCode":18,"carbonModifiers":2304}"#,
        ]
    }

    static let presets = """
    [
      {"id": "B0000000-0000-0000-0000-000000000001", "name": "Home",
       "menuBarAgentPositions": {"module:WiFi": 120, "status:com.example.notes::Item-0": 300, "module:Battery": 80},
       "controlCentreAllowedStates": {},
       "hiddenItemOrderKeys": ["status:com.example.notes::Item-0"],
       "alwaysHiddenItemOrderKeys": [],
       "insertionTarget": {"section": {"hidden": {}}},
       "spacers": [], "createdAt": 800000000, "updatedAt": 800000100},
      {"id": "B0000000-0000-0000-0000-000000000002", "name": "Work",
       "menuBarAgentPositions": {},
       "controlCentreAllowedStates": {"com.example.notes": false},
       "hiddenItemOrderKeys": ["axid:com.apple.MenuBarAgent:com.apple.MenuBarAgent:com.apple.menuextra.battery",
                               "slot:com.example.chat:com.example.chat:1"],
       "alwaysHiddenItemOrderKeys": ["label:com.example.notes:com.example.notes:Notes"],
       "shownItemOrderKeys": ["module:WiFi", "module:Clock"],
       "insertionTarget": {"section": "visible", "beforeKey": "module:WiFi"},
       "automaticDisplayIdentifiers": ["00000000-0000-4000-8000-00000000D15A"],
       "spacers": [{"id": "C0000000-0000-0000-0000-000000000001", "width": 12, "content": {"kind": {"none": {}}, "value": ""},
                    "section": {"visible": {}}, "order": 0}],
       "createdAt": "2026-10-01T09:00:00Z", "updatedAt": "2026-10-02T09:00:00Z"}
    ]
    """

    /// A GoldenGateTriggerDocument with one importable trigger, an any-of
    /// trigger over two apps, and two that Rebrab can't express.
    static let triggerDocument = """
    {"schemaVersion": 1, "triggers": [
      {"id": "D0000000-0000-0000-0000-000000000001", "name": "Sound with Music", "isEnabled": true, "checkInterval": 5,
       "combination": {"all": {}}, "restorationPolicy": {"restorePrevious": {}},
       "action": {"showItems": {"stableKeys": ["module:Sound"]}},
       "conditions": [{"id": "E1", "configuration": {"appRunning": {"bundleIdentifier": "com.apple.Music"}}}]},
      {"id": "D0000000-0000-0000-0000-000000000002", "name": "Either player", "isEnabled": true, "checkInterval": 5,
       "combination": {"any": {}}, "restorationPolicy": {"keepApplied": {}},
       "action": {"showItems": {"stableKeys": ["status:com.example.notes::Item-0"]}},
       "conditions": [{"id": "E2", "configuration": {"appRunning": {"bundleIdentifier": "com.apple.Music"}}},
                      {"id": "E3", "configuration": {"appRunning": {"bundleIdentifier": "com.apple.TV"}}}]},
      {"id": "D0000000-0000-0000-0000-000000000003", "name": "Low battery", "isEnabled": true, "checkInterval": 60,
       "combination": {"all": {}}, "restorationPolicy": {"restorePrevious": {}},
       "action": {"showItems": {"stableKeys": ["module:Battery"]}},
       "conditions": [{"id": "E4", "configuration": {"batteryLevel": {"comparison": {"below": {}}, "percentage": 20}}}]},
      {"id": "D0000000-0000-0000-0000-000000000004", "name": "Switch at work", "isEnabled": true, "checkInterval": 5,
       "combination": {"all": {}}, "restorationPolicy": {"restorePrevious": {}},
       "action": {"activateProfile": {"profileID": "B0000000-0000-0000-0000-000000000002"}},
       "conditions": [{"id": "E5", "configuration": {"appRunning": {"bundleIdentifier": "com.apple.Mail"}}}]}
    ]}
    """

    /// An exported .bartenderconfig file holding one preset and two settings.
    static let configurationFile = """
    {"format": "com.surteesstudios.bartender.config", "formatVersion": 1, "appVersion": "7.2.1",
     "macOSVersion": "27.2", "exportedAt": 800000000,
     "profiles": [{"id": "F0000000-0000-0000-0000-000000000001", "name": "Exported",
                   "menuBarAgentOrder": ["module:Battery", "module:WiFi"], "controlCentreAllowedStates": {},
                   "hiddenItemOrderKeys": ["module:Battery"], "alwaysHiddenItemOrderKeys": [],
                   "insertionTarget": {"section": "hidden"}, "spacers": [], "createdAt": 800000000, "updatedAt": 800000000}],
     "settings": {"UseBartenderBar": true, "GoldenGateTriggerDocument": {"data": "\(Data(#"{"schemaVersion":1,"triggers":[]}"#.utf8).base64EncodedString())"}}}
    """

    /// A Compatibility backup: a property list with trackedApplications as
    /// Data holding the flat key, record, key, record list.
    static func compatibilityBackup(_ states: [(String, Bool)]) throws -> Data {
        var list = [Any]()
        for (bundleID, allowed) in states {
            list.append(["bundle": ["_0": bundleID]])
            list.append(["isAllowed": allowed, "menuItemLocations": [Any](), "location": ["bundle": ["_0": bundleID]]])
        }
        let tracked = try PropertyListSerialization.data(fromPropertyList: list, format: .binary, options: 0)
        return try PropertyListSerialization.data(fromPropertyList: ["trackedApplications": tracked], format: .binary, options: 0)
    }

    /// The Simple layout setup as an XML preferences file, the way a copied
    /// ~/Library/Preferences file arrives.
    static func simpleLayoutPreferencesFile() throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: simpleLayoutDomain(), format: .xml, options: 0)
    }
}
