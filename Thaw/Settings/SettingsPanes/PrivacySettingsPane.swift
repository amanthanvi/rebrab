//
//  PrivacySettingsPane.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import NotchWeather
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
                    .modifier(UpdateBeforeReporting())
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

            // Only while Widgets or the notch's Weather is on: with both off nothing
            // reads the connection, so there is nothing to account for.
            let hasWidgets = appState.moduleHost.isEnabled(.widgets)
            let readers = ConnectionReader.active(hasWidgets: hasWidgets, notch: appState.notchSuite.settings)
            if !readers.isEmpty {
                ThawSection("Local connection status") {
                    ForEach(readers, id: \.self) { reader in
                        Text(reader.explanation)
                            .foregroundStyle(ThawInk.supporting)
                    }
                }
            }
            if hasWidgets {
                if NowPlayingReport.isOffered {
                    ThawSection("Now playing in widgets") {
                        Text("A widget's Now playing step shows what is playing. While a widget uses it, Rebrab writes the title, the artist or whether it is playing, whichever the widget uses, to a file that only your user account can open, for Rebrab Widgets to read. Other apps you run can read it too. The file is deleted when no widget uses the step and when Rebrab quits. A title can come from a web page, a private window included.")
                            .foregroundStyle(ThawInk.supporting)
                    }
                }
            }

            ThawSection("Network access") {
                Text("Automatic network requests are off until you turn them on. Manual update checks and downloads contact GitHub when you request them.")
                    .foregroundStyle(ThawInk.supporting)
                UpdateConsent()
                    .settingsSearchAnchor("privacy.updateChecks")
                NotchNetworkRows()
                WidgetsNetworkRow(settings: appState.settings.widgets)
            }
        }
    }

    /// What asks macOS about this Mac's own connection. NetworkAccessInventoryTests lists the code that does.
    enum ConnectionReader {
        case widgets
        case weather

        /// The ones that are on, in the order the pane shows them.
        static func active(hasWidgets: Bool, notch: NotchSettings) -> [ConnectionReader] {
            var readers: [ConnectionReader] = hasWidgets ? [.widgets] : []
            if notch.isEnabled, notch.isModuleEnabled(WeatherModule.moduleID) { readers.append(.weather) }
            return readers
        }

        var explanation: LocalizedStringResource {
            switch self {
            case .widgets: "The widget icon reads the connection type from macOS on this Mac. It does not contact a server or send network details, and it stops reading when you turn Widgets off in Modules."
            case .weather: "After a failed request, Weather listens for macOS to report that this Mac lost its network or has one again, so it can try again sooner. Listening does not contact a server or send network details. It stops when a forecast arrives or when you turn off Weather or its network access."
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
        case .allowed: "Get macOS notifications for shortcut changes and any weather alerts you enable."
        case .off: "Turn on notifications in System Settings to receive shortcut feedback or weather alerts."
        case .notAsked: "Allow notifications here for weather alerts. A shortcut can also ask the first time it needs to notify you."
        }
    }
}
