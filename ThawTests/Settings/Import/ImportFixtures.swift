//
//  ImportFixtures.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
@testable import Thaw

/// Synthetic settings in the shapes Bartender 6, Ice, Thaw and SaneBar write.
///
/// Every value is made up. Third-party apps are com.example placeholders, and
/// nothing personal (item names from a real bar, paths, licenses, accounts) appears.
enum ImportFixtures {
    /// The placeholder apps the fixtures use, standing in for the installed apps a real import is given.
    static let knownApps: Set<String> = ["com.example.visible", "com.example.hidden", "com.example.quiet", "com.example.spare"]

    static func canonical(_ identifier: String) -> String {
        MenuBarItemTag.canonicalPersistentIdentifier(identifier)
    }

    static var environment: Bartender7Importer.Environment {
        var environment = Bartender7Importer.Environment()
        environment.knownBundleIDs = knownApps
        return environment
    }

    /// A value no report may repeat, planted where a real setup holds private data.
    static let secret = "SYNTHETIC-SECRET-VALUE"

    // MARK: Bartender 6

    static func bartender6Domain() -> [String: Any] {
        [
            "ProfileSettings": [
                "activeProfile": [
                    "name": "Work",
                    "Show": ["com.example.visible-Item-0"],
                    "Hide": ["com.example.hidden-Item-0", "com.example.hidden-Item-1"],
                    "AlwaysHide": ["com.example.quiet-Item-0"],
                    "FutureProfileBlob": ["private": secret],
                ],
                "Travel": [
                    "name": "Travel",
                    "Show": ["com.example.hidden-Item-0"],
                    "Hide": ["com.example.visible-Item-0"],
                ],
            ],
            "MouseExitDelay": 0.35,
            "ShowAllItemsWhenDragging": true,
            "MouseOverMenuBarTogglesBartender": true,
            "UseBartenderBar": false,
            "LicenseKey": secret,
            "FutureRootBlob": ["private": secret],
        ]
    }

    // MARK: Ice

    /// A Command-Space shortcut in the encoding Ice and Rebrab both store.
    static var shortcut: Data {
        Bartender7Shortcuts.encodedCombination(["carbonKeyCode": 49, "carbonModifiers": 0x100]) ?? Data()
    }

    static func iceDomain() -> [String: Any] {
        [
            "ShowOnHover": true,
            "ShowOnScroll": true,
            "ShowOnClick": false,
            "AutoRehide": true,
            "RehideStrategy": 1,
            "RehideInterval": 12.0,
            "EnableAlwaysHiddenSection": true,
            "HideApplicationMenus": false,
            "ShowAllSectionsOnUserDrag": false,
            "ShowContextMenuOnRightClick": false,
            "ShowSectionDividers": true,
            "TempShowInterval": 20.0,
            "ShowOnHoverDelay": 0.7,
            "UseIceBar": true,
            "IceBarLocation": 1,
            "ItemSpacingOffset": 4,
            "IceBarPinnedLocation": 1,
            "hasMigrated0_11_10": true,
            "Hotkeys": [
                "ToggleHiddenSection": shortcut,
                "NotAnAction": shortcut,
            ],
            "FutureBlob": ["private": secret],
        ]
    }

    // MARK: SaneBar

    static func saneBarExport(version: Int = 2) -> Data {
        json([
            "version": version,
            "exportedAt": "2026-07-14T00:00:00Z",
            "settings": [
                "autoRehide": true,
                "rehideDelay": 7,
                "rehideOnAppChange": false,
                "showOnHover": true,
                "showOnScroll": false,
                "showOnClick": true,
                "hoverDelay": 0.4,
                "hideApplicationMenusOnInlineReveal": false,
                "showOnUserDrag": true,
                "alwaysHiddenSectionEnabled": true,
                "alwaysHiddenPinnedItemIds": ["com.example.quiet::axid:Pinned"],
                "useSecondMenuBar": true,
                "hideMainIcon": true,
                "menuBarSpacing": 4,
                "layoutMode": "Live",
                "dividerStyle": "pipe",
                "spacerCount": 2,
                "showOnAppLaunch": true,
                "triggerApps": ["com.example.spare"],
                "requireAuthToShowHiddenIcons": true,
                "scriptTriggerPath": "/synthetic/\(secret).sh",
                "hasCompletedOnboarding": true,
                "hideAllOtherMenuBarItems": true,
                "hideAllOtherVisibleItemIds": [
                    "com.example.visible::axid:Item", "com.apple.menuextra.wifi", "com.example.spare::statusItem:2", "com.example.spare",
                ],
                "menuBarAppearance": [
                    "isEnabled": true, "useLiquidGlass": false,
                    "tintColor": "#112233", "tintOpacity": 0.4, "tintColorDark": "#CCDDEE", "tintOpacityDark": 0.6,
                    "hasShadow": true, "hasBorder": true, "borderColor": "#808080", "borderWidth": 2,
                    "hasRoundedCorners": true, "cornerRadius": 8,
                ],
            ],
            "savedProfiles": [["name": "private", "blob": secret]],
            "layoutSnapshot": ["mainPosition": 100],
        ])
    }

    // MARK: Helpers

    static func json(_ object: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }

    static func plist(_ domain: [String: Any]) -> Data {
        (try? PropertyListSerialization.data(fromPropertyList: domain, format: .xml, options: 0)) ?? Data()
    }

    /// Every word a report holds, for checking that no value leaked into it.
    static func text(of report: Bartender7ImportReport) -> String {
        report.entries.map { "\($0.subject) \($0.outcome)" }.joined(separator: "\n")
    }
}
