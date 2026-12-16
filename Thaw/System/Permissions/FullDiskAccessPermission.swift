//
//  FullDiskAccessPermission.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Cocoa

/// The grant that lets Rebrab write the menu bar layout table
/// (TrailingItemPreferredPositions) through MenuBarControl. Without it Rebrab
/// hides and shows items but cannot move them; it never falls back to a
/// synthetic Command-drag.
///
/// The table sits in MenuBarAgent's group container, which macOS refuses
/// silently with no consent prompt. Picking the file in an open panel grants
/// that file alone and is offered first; Full Disk Access (settingsURL) is
/// offered once a dismissed panel sets wasDeclined.
///
/// Optional: without it Rebrab launches, hides and shows items, and Layout
/// says that moving items needs the grant.
final class FullDiskAccessPermission: Permission {
    /// The legacy Privacy_AllFiles link still opens Full Disk Access on macOS 27.
    private static let settingsPane = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
    )

    init(
        stub: PermissionStub? = nil,
        mirroredCheck: (() -> Bool)? = nil,
        mirroredRequest: ((@escaping @MainActor @Sendable (Bool, Bool) -> Void) -> Void)? = nil
    ) {
        super.init(
            title: String(localized: "Menu Bar Layout Access"),
            iconName: "checkmark.shield",
            iconColor: .indigo,
            details: [
                String(localized: "Lets \(Constants.displayName) change the order of menu bar items. Without it \(Constants.displayName) can still hide and show items, but not move them."),
                String(localized: "macOS keeps that order in one file (~/Library/Group Containers/com.apple.MenuBar) and shows no prompt for it. Picking it is your consent: \(Constants.displayName) reads it to place items and writes it only to move them, keeping a record so it can put the original order back."),
                String(localized: "Choosing that file in the window that opens gives \(Constants.displayName) access to it alone. Each build of \(Constants.displayName) keeps its own access."),
            ],
            summary: String(localized: "To reorder items, choose the suggested layout file. This grants access to that file alone."),
            declinedHint: String(localized: "You can skip this step or choose the file again. Full Disk Access gives \(Constants.displayName) broader access."),
            requestOpensFilePanel: true,
            // Asked for with Accessibility, but hiding works without it, so
            // Rebrab starts and Layout offers the grant again (ADR 0014, 5).
            isRequired: false,
            settingsURL: Self.settingsPane,
            check: mirroredCheck ?? {
                // MenuBarControl's grant: a bookmark of the picked file, or
                // verified Full Disk Access. A file that merely opens is not
                // the user's consent, so it doesn't count (ADR 0014, M2 notes).
                MenuBarMechanism.shared.grantState(.table).isUsableForWrites
            },
            request: mirroredRequest ?? { completion in
                let granted = MenuBarMechanism.shared.requestGrant(.table)
                // Report the panel as a prompt, or the base class would open the
                // Full Disk Access pane behind it. A dismissal sets wasDeclined.
                completion(granted, true)
            },
            stub: stub
        )
    }
}

/// Access to Control Center's list of apps allowed in the menu bar, for the
/// Per-app hiding method only: it switches apps off there, as System Settings
/// does, instead of holding an assertion. Optional, and asked for only when
/// Per-app is chosen.
final class ControlCenterAppListPermission: Permission {
    init(
        stub: PermissionStub? = nil,
        mirroredCheck: (() -> Bool)? = nil,
        mirroredRequest: ((@escaping @MainActor @Sendable (Bool, Bool) -> Void) -> Void)? = nil
    ) {
        super.init(
            title: String(localized: "Control Center App List"),
            iconName: "switch.2",
            iconColor: .teal,
            details: [
                String(localized: "Needed only for the Per-app hiding method, which hides an app the way System Settings \(Constants.menuArrow) Menu Bar does. Managing Apple items needs a separate choice in Layout."),
                String(localized: "Choosing the file in the window that opens gives \(Constants.displayName) access to it alone. Apps hidden this way stay hidden if \(Constants.displayName) is deleted; turn them back on in System Settings \(Constants.menuArrow) Menu Bar."),
            ],
            summary: String(localized: "Hide apps the way System Settings does (Per-app hiding)."),
            requestOpensFilePanel: true,
            isRequired: false,
            settingsURL: nil,
            check: mirroredCheck ?? {
                MenuBarMechanism.shared.grantState(.tracked).isUsableForWrites
            },
            request: mirroredRequest ?? { completion in
                completion(MenuBarMechanism.shared.requestGrant(.tracked), true)
            },
            stub: stub
        )
    }
}
