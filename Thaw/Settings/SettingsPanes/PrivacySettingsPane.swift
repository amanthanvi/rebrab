//
//  PrivacySettingsPane.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawModuleKit
import ThawUI

/// What the app may see and where anything goes: the permissions it holds,
/// the apps it lets change its settings, the pixels it reads, and the
/// network calls it makes. The move record lives on Troubleshooting, beside
/// the diagnostic log it mirrors.
struct PrivacySettingsPane: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        ThawForm {
            SettingsPrivacyNotice(
                title: "No tracking or analytics",
                message: "\(Constants.displayName) keeps your layout and permission checks on this Mac. Optional network features are listed below. Scripts and programs you choose can make their own connections."
            )

            ThawSection("Questions about privacy?") {
                PrivacyQuestionsDisclaimer()
            }

            ThawSection("Permissions") {
                if let line = Self.lostWhileRunningLine(appState.permissions.notices) {
                    Text(line)
                        .foregroundStyle(ThawInk.supporting)
                }
                ForEach(appState.permissions.allPermissions) { permission in
                    permissionRow(permission)
                        .settingsSearchAnchor(Self.searchAnchor(for: permission))
                }
                notificationsRow(appState.userNotificationManager.permission)
                    .settingsSearchAnchor("privacy.notifications")
            }

            if NotchModuleRegistry.offersPermissions {
                NotchPermissionsSection(screenRecording: appState.permissions.screenRecording)
            }

            RevealLockSection()

            OtherAppsSection(settings: appState.settings.privacy)

            CaptureInspectorSection()

            // Only while the status icon is on: with it off nothing reads the
            // connection, so there is nothing to account for.
            if appState.moduleHost.isEnabled(.widgets) {
                ThawSection("Local connection status") {
                    Text("The widget icon reads the connection type from macOS on this Mac. It does not contact a server or send network details, and it stops reading when you turn Widgets off in Modules.")
                        .foregroundStyle(ThawInk.supporting)
                }
                if NowPlayingReport.isOffered {
                    ThawSection("Now playing in widgets") {
                        Text("A widget's Now playing step shows what is playing. While a widget uses it, Rebrab writes the title, the artist or whether it is playing, whichever the widget uses, to a file that only your user account can open, for Rebrab Widgets to read. Other apps you run can read it too. The file is deleted when no widget uses the step and when Rebrab quits. A title can come from a web page, a private window included.")
                            .foregroundStyle(ThawInk.supporting)
                    }
                }
            }

            ThawSection("Network access") {
                Text("This build of \(Constants.displayName) makes no network calls of its own. The only ones it can make are listed here, each behind its own switch, and all are off until you turn them on.")
                    .foregroundStyle(ThawInk.supporting)
                NotchNetworkRows()
                WidgetsNetworkRow(settings: appState.settings.widgets)
            }
        }
    }

    // MARK: Permissions

    /// The line over the rows when a grant went while Rebrab ran (ONB-016); nil otherwise.
    static func lostWhileRunningLine(_ notices: PermissionNotices) -> LocalizedStringResource? {
        guard notices.anyLost else { return nil }
        return "A permission was turned off while \(Constants.displayName) was running. Turn it on again here or in System Settings."
    }

    /// One permission: what it is, why the app asks, and the control that
    /// changes it.
    private func permissionRow(_ permission: Permission) -> some View {
        HStack(alignment: .firstTextBaseline) {
            PermissionLabel(permission: permission)
            Spacer()
            PermissionStatusControl(permission: permission)
        }
        .annotation {
            Text(permission.details.joined(separator: " "))
        }
    }

    /// Asked for only when Thaw first notifies, so a refusal would otherwise never show.
    /// The search entry for a permission's row.
    /// The settings search anchor for a permission's row. Each permission has its
    /// own: a shared anchor scrolls and flashes whichever row comes first.
    private static func searchAnchor(for permission: Permission) -> String {
        switch permission {
        case is AccessibilityPermission: "privacy.accessibility"
        case is ScreenRecordingPermission: "privacy.screenRecording"
        case is FullDiskAccessPermission: "privacy.fullDiskAccess"
        case is ControlCenterAppListPermission: "privacy.controlCenterAppList"
        default: "privacy.\(permission.iconName)"
        }
    }

    private func notificationsRow(_ permission: NotificationPermission) -> some View {
        HStack(alignment: .firstTextBaseline) {
            PermissionLabel(permission: permission)
            Spacer()
            PermissionStatusControl(permission: permission)
        }
        .annotation {
            Text(Self.notificationsNote(permission.authorization))
        }
    }

    static func notificationsNote(_ authorization: NotificationAuthorization) -> LocalizedStringResource {
        switch authorization {
        case .allowed: "\(Constants.displayName) can tell you when a shortcut changes a setting."
        case .off: "Notifications are off. \(Constants.displayName) can't tell you about shortcut changes."
        case .notAsked: "\(Constants.displayName) asks the first time it has something to tell you."
        }
    }
}
