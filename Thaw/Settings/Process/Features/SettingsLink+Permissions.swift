//
//  SettingsLink+Permissions.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarControl
import ThawCapture

/// Accessibility and Screen Recording as the app reads them (ONB-016). The app's PermissionWatch is the one reader after
/// launch; the settings process shows its answers and never reads either grant itself, so a pane there can't disagree
/// with the app. A Grant pressed there still asks there: macOS keeps one record for the bundle.
@MainActor
enum PermissionsLink {
    /// The app's reads and notices, sent at once and on every change.
    static let status = "permissions.status"
    /// Asked of the app: read both grants now, as the settings process came to the front or a pane opened.
    static let readNow = "permissions.readNow"
    /// Asked of the app: show the file picker for a picked-file grant in the host app, blocked during reset.
    static let requestGrant = "permissions.requestGrant"

    struct Status: Codable, Equatable {
        var accessibility: Bool
        var screenRecording: Bool
        var layoutTableGrant = false
        var controlCenterGrant = false
        var grantsRevocationGeneration = 0
        var notices: PermissionNotices
    }

    struct GrantAnswer: Codable, Equatable {
        var granted: Bool
    }

    static func app(
        _ permissions: AppPermissions,
        mechanism: MenuBarMechanism = .shared,
        session: MenuBarControlSession = .shared,
        requestGrant: (@MainActor (GrantTarget) -> Bool)? = nil
    ) -> SettingsAppFeature {
        SettingsAppFeature(
            statuses: [status: { [weak permissions] in permissions.flatMap { SettingsLinkPayload.encode($0.statusForSettings) } }],
            commands: [
                readNow: { [weak permissions] _ in
                    permissions?.readNow(cause: "Settings asked")
                    permissions?.fullDiskAccess.refreshStatus()
                    permissions?.controlCenterAppList.refreshStatus()
                },
            ],
            requests: [
                self.requestGrant: { [weak permissions] payload in
                    guard let target = SettingsLinkPayload.decode(GrantTarget.self, from: payload) else {
                        throw SettingsRequestError.unreadable
                    }
                    let granted: Bool
                    if mechanism.canRequestGrant(exclusiveOperation: session.activeExclusiveOperation) {
                        granted = requestGrant?(target) ?? mechanism.requestGrant(target)
                    } else {
                        granted = false
                    }
                    permissions?.fullDiskAccess.refreshStatus()
                    permissions?.controlCenterAppList.refreshStatus()
                    guard let encoded = SettingsLinkPayload.encode(GrantAnswer(granted: granted)) else {
                        throw SettingsRequestError.unreadable
                    }
                    return encoded
                },
            ]
        )
    }

    /// Forwards a picked-file grant request from the settings child to the host app.
    static func requestGrantFromHost(
        _ target: GrantTarget,
        completion: @escaping @MainActor @Sendable (Bool, Bool) -> Void
    ) {
        SettingsProcessParentAuth.yieldActivationToHost()
        guard let remote = SettingsRemote.current else {
            completion(false, true)
            return
        }
        Task { @MainActor in
            let answer: GrantAnswer? = try? await remote.request(
                requestGrant,
                target,
                patience: OnboardingLink.patience
            )
            completion(answer?.granted ?? false, true)
        }
    }

    /// The settings process takes the app's status as its own, without a read: the rows, the notices and ThawCapture's
    /// cache, so the panes' static reads of it hold too.
    static func child(_ permissions: AppPermissions) -> SettingsChildFeature {
        SettingsChildFeature(statuses: [
            status: { [weak permissions] payload in
                guard let permissions, let status = SettingsLinkPayload.decode(Status.self, from: payload) else { return }
                permissions.adoptAppStatus(status)
            },
        ])
    }
}

/// What a grant's change while Rebrab ran left to say (ONB-016).
nonisolated struct PermissionNotices: Codable, Equatable, Sendable {
    /// Accessibility was there and went while Rebrab ran.
    var accessibilityLost = false
    /// Screen Recording was there and went while Rebrab ran.
    var screenRecordingLost = false
    /// Screen Recording came back while Rebrab ran; captures may need a relaunch.
    var screenRecordingPendingRelaunch = false
    /// Accessibility came back, but apps still refuse Rebrab's reads until it relaunches.
    var regainNeedsRelaunch = false

    var anyLost: Bool {
        accessibilityLost || screenRecordingLost
    }
}

/// The settings process's copy of the app's status. It starts from one preflight read, which never asks, so a pane
/// doesn't show a grant missing before the app's first status arrives.
@MainActor
@Observable
final class PermissionMirror {
    private(set) var accessibility: Bool
    private(set) var screenRecording: Bool
    private(set) var layoutTableGrant = false
    private(set) var controlCenterGrant = false
    private(set) var grantsRevocationGeneration = 0
    private(set) var notices = PermissionNotices()
    @ObservationIgnored private var activation: NSObjectProtocol?
    @ObservationIgnored private let center: NotificationCenter

    init(
        seed: PermissionWatch.Read = .live,
        center: NotificationCenter = .default,
        askApp: @escaping @MainActor () -> Void = { SettingsRemote.current?.perform(PermissionsLink.readNow) }
    ) {
        accessibility = seed.accessibility()
        screenRecording = seed.screenRecordingPreflight()
        self.center = center
        // Coming to the front is when someone returns from System Settings: the app reads, and its answer comes back.
        activation = center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { askApp() }
        }
    }

    isolated deinit {
        activation.map(center.removeObserver)
    }

    func take(_ status: PermissionsLink.Status) {
        accessibility = status.accessibility
        screenRecording = status.screenRecording
        layoutTableGrant = status.layoutTableGrant
        controlCenterGrant = status.controlCenterGrant
        grantsRevocationGeneration = status.grantsRevocationGeneration
        notices = status.notices
    }
}

extension AppPermissions {
    /// What the settings process is sent: the grants as the app holds them, and its watch's notices.
    var statusForSettings: PermissionsLink.Status {
        PermissionsLink.Status(
            accessibility: accessibility.hasPermission,
            screenRecording: screenRecording.hasPermission,
            layoutTableGrant: fullDiskAccess.hasPermission,
            controlCenterGrant: controlCenterAppList.hasPermission,
            grantsRevocationGeneration: MenuBarMechanism.shared.grantsRevocationGeneration,
            notices: notices
        )
    }

    /// The notices: the watch's in the app, the app's copy in the settings process.
    var notices: PermissionNotices {
        if let mirror { return mirror.notices }
        return PermissionNotices(
            accessibilityLost: watch.lostWhileRunning.contains(.accessibility),
            screenRecordingLost: watch.lostWhileRunning.contains(.screenRecording),
            screenRecordingPendingRelaunch: watch.screenRecordingPendingRelaunch,
            regainNeedsRelaunch: watch.regainNeedsRelaunch
        )
    }

    /// Reads both grants now: the app's watch reads, or in the settings process the app is asked to.
    func readNow(cause: String) {
        if mirror != nil {
            SettingsRemote.current?.perform(PermissionsLink.readNow)
        } else {
            watch.readNow(screenRecordingWhileUngranted: true, cause: cause)
        }
    }

    /// The settings process takes the app's status: no system read, no request.
    func adoptAppStatus(
        _ status: PermissionsLink.Status,
        stopActiveScopes: () -> Void = { MenuBarMechanism.shared.control.grants.stopAllActiveScopes() }
    ) {
        let hadTable = fullDiskAccess.hasPermission || (mirror?.layoutTableGrant ?? false)
        let hadTracked = controlCenterAppList.hasPermission || (mirror?.controlCenterGrant ?? false)
        let previousRevocationGeneration = mirror?.grantsRevocationGeneration ?? 0
        mirror?.take(status)
        accessibility.adopt(status.accessibility)
        screenRecording.adopt(status.screenRecording)
        fullDiskAccess.adopt(status.layoutTableGrant)
        controlCenterAppList.adopt(status.controlCenterGrant)
        ScreenCapture.adoptCachedScreenRecordingPermission(status.screenRecording)
        if (hadTable && !status.layoutTableGrant)
            || (hadTracked && !status.controlCenterGrant)
            || status.grantsRevocationGeneration > previousRevocationGeneration
        {
            stopActiveScopes()
        }
    }
}
