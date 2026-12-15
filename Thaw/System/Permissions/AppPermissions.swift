//
//  AppPermissions.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControl
import MenuBarModel

/// The slice of AppPermissions views read, so previews can supply stand-ins.
/// The house pattern for views over long-lived subsystems: inject a narrow
/// protocol rather than reaching through AppState.
@MainActor
protocol PermissionsManaging: AnyObject, Observable {
    /// The state of the app's granted permissions.
    var permissionsState: AppPermissions.PermissionsState { get }

    /// The permissions required for full app functionality.
    var allPermissions: [Permission] { get }
}

/// A type that manages the permissions of the app.
@MainActor
@Observable
final class AppPermissions: PermissionsManaging {
    /// Keys to access individual permissions.
    enum PermissionKey {
        /// Identifies AppPermissions.accessibility.
        case accessibility
        /// Identifies AppPermissions.screenRecording.
        case screenRecording
        /// Identifies AppPermissions.fullDiskAccess.
        case fullDiskAccess
        /// Identifies AppPermissions.controlCenterAppList.
        case controlCenterAppList
        // The notch suite's permissions (ADR 0016 §3). They stay out of allPermissions and
        // requiredPermissions, so onboarding and permissionsState never count them; each is
        // asked for only when a notch module that needs it is switched on. The menu bar under
        // the notch uses screenRecording. NotchPermissionAccess reads and asks for these.
        /// Apple Events to one app at a time, so never granted as a whole.
        case automation
        /// Only for Weather's "Use my location".
        case location
        case calendars
        /// Only when AirPods and Beats, or Other Bluetooth devices, are switched on in HUDs and AirPods.
        case bluetooth
        /// For the media key tap behind the notch's HUDs.
        case inputMonitoring
        /// Paste from Other Apps, for Clipboard History. Only System Settings can allow it.
        case pasteboard
    }

    /// The state of the app's granted permissions.
    enum PermissionsState: Equatable {
        /// At least one required permission hasn't been granted.
        case missing
        /// Every permission, required or not, has been granted.
        case hasAll
        /// All required permissions are granted, but at least one optional
        /// permission is missing, the app can run in limited mode.
        case hasRequired
    }

    /// The manager's logger.
    let diagLog = DiagLog(category: "Permissions")

    /// The permission for Accessibility features.
    let accessibility: AccessibilityPermission

    /// The permission for Screen Recording features.
    let screenRecording: ScreenRecordingPermission

    /// Optional access to the layout file. Rebrab can hide and show items without it.
    let fullDiskAccess: FullDiskAccessPermission

    /// Control Center's app list, for native app hiding. Optional.
    let controlCenterAppList: ControlCenterAppListPermission

    /// Fired after any permission's granted state transitions, for owners
    /// that must react to a specific grant, e.g. re-arming machinery that
    /// stood down while the permission was missing.
    @ObservationIgnored
    var onPermissionTransition: ((Permission, Bool) -> Void)?

    /// The state of the app's granted permissions.
    private(set) var permissionsState: PermissionsState = .missing

    /// Reads Accessibility and Screen Recording after launch, when the polls have stopped (ONB-016). Only the app starts it;
    /// tests set their own.
    @ObservationIgnored
    lazy var watch = PermissionWatch(permissions: self)

    /// In the settings process, the app's reads of Accessibility and Screen Recording, which its two Permissions check
    /// instead of the system (PermissionsLink). Nil in the app.
    @ObservationIgnored
    let mirror: PermissionMirror?

    /// The permissions required for full app functionality.
    var allPermissions: [Permission] {
        // Listing fullDiskAccess here surfaces its row in every permissions UI;
        // it asks via a panel on the layout-table file, FDA being the fallback.
        // Required grants come first. Control Center's app list is asked for
        // only once the Per-app hiding method is chosen (ADR 0014, Decision 5).
        Defaults.bool(forKey: .enableNativeAppHiding)
            ? [accessibility, fullDiskAccess, screenRecording, controlCenterAppList]
            : [accessibility, fullDiskAccess, screenRecording]
    }

    /// The permissions required for basic app functionality.
    var requiredPermissions: [Permission] {
        allPermissions.filter(\.isRequired)
    }

    /// Creates a new permissions manager. Previews pass stubbed permissions.
    init(
        accessibility: AccessibilityPermission = AccessibilityPermission(),
        screenRecording: ScreenRecordingPermission = ScreenRecordingPermission(),
        fullDiskAccess: FullDiskAccessPermission = FullDiskAccessPermission(),
        controlCenterAppList: ControlCenterAppListPermission = ControlCenterAppListPermission(),
        mirror: PermissionMirror? = nil
    ) {
        self.mirror = mirror
        self.accessibility = accessibility
        self.screenRecording = screenRecording
        self.fullDiskAccess = fullDiskAccess
        self.controlCenterAppList = controlCenterAppList
        self.updatePermissionsState()
        // Permission is @Observable, so changes arrive via onChange.
        for permission in allPermissions {
            permission.onChange = { [weak self] in
                guard let self else { return }
                updatePermissionsState()
                onPermissionTransition?(permission, permission.hasPermission)
            }
        }
    }

    /// The app's own, or in the settings process one whose Accessibility and Screen Recording follow the app's.
    static func forThisProcess() -> AppPermissions {
        if let forTesting { return forTesting }
        guard SettingsProcessApp.isRequested else { return AppPermissions() }
        return mirroringApp(PermissionMirror())
    }

    /// Tests: the permissions an AppState made in this task takes, with stubbed checks.
    @TaskLocal static var forTesting: AppPermissions?

    /// Accessibility, Screen Recording, and both picked-file grants checked against the mirror, never the system.
    /// Picked-file grant requests forward to the host app so the settings child never opens security-scoped bookmarks.
    static func mirroringApp(
        _ mirror: PermissionMirror,
        requestGrant: @escaping @MainActor (GrantTarget, @escaping @MainActor @Sendable (Bool, Bool) -> Void) -> Void
            = PermissionsLink.requestGrantFromHost
    ) -> AppPermissions {
        AppPermissions(
            accessibility: AccessibilityPermission(mirroredCheck: { mirror.accessibility }),
            screenRecording: ScreenRecordingPermission(mirroredCheck: { mirror.screenRecording }),
            fullDiskAccess: FullDiskAccessPermission(
                mirroredCheck: { mirror.layoutTableGrant },
                mirroredRequest: { completion in requestGrant(.table, completion) }
            ),
            controlCenterAppList: ControlCenterAppListPermission(
                mirroredCheck: { mirror.controlCenterGrant },
                mirroredRequest: { completion in requestGrant(.tracked, completion) }
            ),
            mirror: mirror
        )
    }

    /// Updates the current permissions state.
    private func updatePermissionsState() {
        if allPermissions.allSatisfy(\.hasPermission) {
            permissionsState = .hasAll
        } else if requiredPermissions.allSatisfy(\.hasPermission) {
            permissionsState = .hasRequired
        } else {
            permissionsState = .missing
        }
    }

    /// Refreshes permission grants from the system immediately.
    ///
    /// Also re-arms exhausted ungranted polls, since callers are surfaces the
    /// user is looking at.
    func refreshPermissionsState() {
        for permission in allPermissions {
            permission.resumePollingIfNeeded()
            permission.refreshStatus()
        }
        updatePermissionsState()
    }

    /// Refreshes every grant, waiting for asynchronous system probes before
    /// publishing the aggregate state. Re-arms ungranted polls like the
    /// synchronous variant above.
    func refreshPermissionsState() async {
        for permission in allPermissions {
            permission.resumePollingIfNeeded()
            await permission.refreshStatus()
        }
        updatePermissionsState()
    }

    /// Stops running all permissions checks.
    func stopAllChecks() {
        diagLog.info("Stopping all permissions checks")
        for permission in allPermissions {
            permission.stopCheck()
        }
    }
}
