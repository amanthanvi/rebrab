//
//  MenuBarControlStatus.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import ThawUI

/// What stands between Rebrab and the menu bar right now, and the way back to
/// the original layout (ADR 0014, Decisions 3 to 5). Shown in Layout's options.
struct MenuBarControlStatus: View {
    struct GrantWarningAction {
        let title: LocalizedStringResource
        let message: LocalizedStringResource
        let actionTitle: LocalizedStringResource
        let action: @MainActor () -> Void
    }

    @Environment(AppState.self) private var appState
    /// What the Layout pane last read from the section controller.
    let isHidingUnavailable: Bool
    var permissionsOverride: AppPermissions?
    var mechanismOverride: MenuBarMechanism?
    var onFileAccessDidChangeOverride: (() -> Void)?
    /// Bumped to re-read the mechanism after an action.
    @State private var refresh = 0
    @State private var confirmsRestore = false

    private var resolvedPermissions: AppPermissions {
        permissionsOverride ?? appState.permissions
    }

    private var mechanism: MenuBarMechanism {
        mechanismOverride ?? MenuBarMechanism.shared
    }

    private func notifyFileAccessChanged() {
        if let onFileAccessDidChangeOverride {
            onFileAccessDidChangeOverride()
        } else {
            appState.menuBarManager.sectionController.fileAccessDidChange()
        }
    }

    /// Why nothing can be hidden right now, or nil while hiding works.
    private var unavailableReason: String? {
        let controller = appState.menuBarManager.sectionController
        guard isHidingUnavailable || controller.isHidingUnavailable else { return nil }
        return (controller as? RebrabSectionController)?.hidingUnavailableReason
            ?? String(localized: "\(Constants.displayName) isn't controlling the menu bar right now.")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ThawSpacing.row) {
            if let unavailableReason {
                SettingsWarningPill(
                    title: "Hiding unavailable",
                    message: "\(unavailableReason)",
                    tint: .orange,
                    actionTitle: unavailableActionTitle
                ) {
                    if let conflictingApp {
                        conflictingApp.terminate()
                    } else if needsTrackedGrant {
                        Self.requestTrackedGrant(via: resolvedPermissions)
                    }
                    MenuBarControlSession.shared.checkCoexistence()
                    notifyFileAccessChanged()
                    refresh += 1
                }
            } else if let problem = mechanism.hidingProblem {
                SettingsWarningPill(
                    title: "Some items couldn't be hidden",
                    message: "\(problem)",
                    tint: .orange,
                    actionTitle: needsTrackedGrant ? "Grant Access…" : "Try Again"
                ) {
                    if needsTrackedGrant { trackedGrantAction() } else {
                        notifyFileAccessChanged()
                        refresh += 1
                    }
                }
            }
            if let problem = mechanism.journalProblem {
                if mechanism.journalIsQuarantined {
                    SettingsWarningPill(
                        title: "\(Constants.displayName)'s record of its changes can't be read",
                        message: "It was moved aside, so the original layout can't be restored from it, and \(Constants.displayName) won't hide with Per-app or move items until you accept that. \(problem)",
                        tint: .orange,
                        actionTitle: "Accept and Continue"
                    ) {
                        mechanism.acknowledgeJournalQuarantine()
                        appState.menuBarManager.sectionController.fileAccessDidChange()
                        refresh += 1
                    }
                } else {
                    SettingsWarningPill(
                        title: "\(Constants.displayName)'s record of its changes can't be read",
                        message: "\(problem) Use the build of \(Constants.displayName) that wrote it to restore the original layout.",
                        tint: .orange
                    )
                }
            }
            if let pill = tableGrantPill {
                SettingsWarningPill(
                    title: pill.title,
                    message: pill.message,
                    tint: .orange,
                    actionTitle: pill.actionTitle,
                    action: pill.action
                )
            }
            if mechanism.mode == .standard {
                Text("Standard hiding: while anything is hidden, macOS also hides Focus, Live Activities, Apple items other than Battery, Bluetooth, Clock, Displays, Keyboard, Sound, Wi-Fi, Screen Mirroring and Control Center, and every app running from outside the Applications folder. Opening such an app’s hidden item from search doesn’t show it. Those other Apple items can’t be hidden one at a time: putting one in a hidden section hides all of them.")
                    .font(ThawType.caption)
                    .foregroundStyle(ThawInk.supporting)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Items of one app share a visibility. The Clock and Control Center can’t move, and nothing goes to their right. Items that show changing text may drift.")
                .font(ThawType.caption)
                .foregroundStyle(ThawInk.supporting)
                .fixedSize(horizontal: false, vertical: true)
            Button("Restore Original Layout and Quit…") {
                confirmsRestore = true
            }
            .buttonStyle(.settingsGlass)
            .disabled(!MenuBarControlSession.shared.hasJournaledChanges)
            .help("Shows everything \(Constants.displayName) hid and puts back the order the menu bar had before \(Constants.displayName) changed it, then quits.")
            .accessibilityIdentifier("rebrab.restoreOriginalLayout")
            .alert("Restore the original layout and quit?", isPresented: $confirmsRestore) {
                Button("Restore and Quit") {
                    Task { @MainActor in await MenuBarControlSession.shared.restoreAndQuit() }
                }
                Button("Cancel", role: .cancel) {
                    // Closing the alert is all Cancel does.
                }
            } message: {
                Text(MenuBarControlSession.restoreExplanation)
            }
        }
        // Re-read the mechanism after an action here.
        .id(refresh)
    }

    /// Routes table-grant requests through `AppPermissions` (host picker in-app, IPC forward in Settings child).
    static func requestTableGrant(via permissions: AppPermissions) {
        permissions.fullDiskAccess.performRequest()
    }

    /// Routes Control Center grant requests through `AppPermissions` (host picker in-app, IPC forward in Settings child).
    static func requestTrackedGrant(via permissions: AppPermissions) {
        permissions.controlCenterAppList.performRequest()
    }

    /// Whether grant warnings should show (live host or host-mirrored settings child, never test host).
    static func shouldShowTableGrantWarning(permissions: AppPermissions, mechanism: MenuBarMechanism) -> Bool {
        (mechanism.isLiveSystemAllowed || permissions.mirror != nil) && !permissions.fullDiskAccess.hasPermission
    }

    static func shouldNeedTrackedGrant(permissions: AppPermissions, mechanism: MenuBarMechanism) -> Bool {
        (mechanism.isLiveSystemAllowed || permissions.mirror != nil)
            && !permissions.controlCenterAppList.hasPermission
            && (mechanism.mode == .perApp || mechanism.hasJournaledPerAppHides)
    }

    /// Production action descriptor bound directly to the Table-grant `SettingsWarningPill` in `body`.
    var tableGrantPill: GrantWarningAction? {
        let permissions = resolvedPermissions
        guard Self.shouldShowTableGrantWarning(permissions: permissions, mechanism: mechanism) else {
            return nil
        }
        return GrantWarningAction(
            title: "Moving items needs access to the layout file",
            message: "\(Constants.displayName) can hide and show items, but it can't change their order until you choose “com.apple.MenuBar.plist” in the file window.",
            actionTitle: "Grant Access…",
            action: {
                Self.requestTableGrant(via: permissions)
                notifyFileAccessChanged()
                if onFileAccessDidChangeOverride == nil { refresh += 1 }
            }
        )
    }

    /// Production action bound directly to the Control Center grant button in `body`.
    var trackedGrantAction: @MainActor () -> Void {
        let permissions = resolvedPermissions
        return {
            Self.requestTrackedGrant(via: permissions)
            notifyFileAccessChanged()
            if onFileAccessDidChangeOverride == nil { refresh += 1 }
        }
    }

    private var showsTableGrantWarning: Bool {
        Self.shouldShowTableGrantWarning(permissions: resolvedPermissions, mechanism: mechanism)
    }

    /// Per-app hiding, or a replay of an earlier session's Per-app hides, is waiting for Control Center's file.
    private var needsTrackedGrant: Bool {
        Self.shouldNeedTrackedGrant(permissions: resolvedPermissions, mechanism: mechanism)
    }

    private var unavailableActionTitle: LocalizedStringResource {
        if let conflictingApp { return "Quit \(conflictingApp.localizedName ?? "It")" }
        return needsTrackedGrant ? "Grant Access…" : "Check Again"
    }

    private var conflictingApp: NSRunningApplication? {
        MenuBarControlSession.shared.conflictingApplications().first
    }
}
