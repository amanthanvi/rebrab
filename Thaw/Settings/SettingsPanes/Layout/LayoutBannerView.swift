//
//  LayoutBannerView.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// The Layout pane's one warning (LayoutBanner), and under it the relaunch a grant that came back while Rebrab ran may
/// still need (ONB-016).
struct LayoutBannerView: View {
    @Environment(AppState.self) private var appState
    let banner: LayoutBanner?
    let switchedOffNames: [String]
    let unseenHostBundleIDs: Set<String>
    let namesNotDrawn: [String]
    /// Why a Relaunch didn't happen, shown instead of a button that silently does nothing.
    @Binding var relaunchErrorMessage: String?

    var body: some View {
        let permissions = appState.permissions
        switch banner {
        case .deniedBySystem:
            ThawPlacementWarning(block: .deniedBySystem)
        case .accessibilityOff:
            SettingsWarningPill(
                title: "Accessibility is off",
                message: "\(Constants.displayName) can't see, open or move menu bar items without Accessibility. Turn it on again in System Settings \(Constants.menuArrow) Privacy & Security \(Constants.menuArrow) Accessibility.",
                systemImage: "accessibility",
                actionTitle: "Open Privacy Settings…",
                action: { appState.navigationState.settingsNavigationIdentifier = .privacy },
                secondaryActionTitle: "Open System Settings",
                secondaryAction: { permissions.accessibility.openSettingsPane() }
            )
        case .switchedOffInSystemSettings:
            SystemSwitchWarning(names: switchedOffNames)
        case .outOfReach:
            SettingsWarningPill(
                title: "Some menu bar items are out of reach",
                message: Self.outOfReachMessage(for: unseenHostBundleIDs),
                systemImage: "eye.trianglebadge.exclamationmark",
                actionTitle: "Relaunch \(Constants.displayName)",
                action: relaunch
            )
        case .outOfRoom:
            OutOfRoomWarning(hiddenItemNames: namesNotDrawn)
        case .iconNotDrawn: MissingIconNotice()
        case .noScreenRecording:
            noScreenRecording(lostWhileRunning: permissions.notices.screenRecordingLost)
        case nil:
            EmptyView()
        }
        if let message = Self.relaunchMessage(banner: banner, notices: permissions.notices) {
            SettingsWarningPill(
                title: "Relaunch \(Constants.displayName) to finish",
                message: message,
                systemImage: "arrow.clockwise",
                actionTitle: "Relaunch \(Constants.displayName)",
                action: relaunch
            )
        }
    }

    /// Screen Recording turned off while Rebrab ran is turned on in System Settings: asking again shows no prompt.
    private func noScreenRecording(lostWhileRunning: Bool) -> some View {
        let screenRecording = appState.permissions.screenRecording
        let action: () -> Void = lostWhileRunning ? { screenRecording.openSettingsPane() } : { screenRecording.performRequest() }
        return SettingsWarningPill(
            title: "Showing app icons",
            message: lostWhileRunning
                ? "Screen Recording was turned off. Turn it on again in System Settings \(Constants.menuArrow) Privacy & Security \(Constants.menuArrow) Screen Recording to see your real menu bar icons."
                : "Add Screen Recording to see your real menu bar icons instead.",
            systemImage: "eye.slash",
            actionTitle: lostWhileRunning ? "Open System Settings" : "Grant Access",
            action: action
        )
    }

    private func relaunch() {
        do {
            try AppRelauncher.relaunch()
        } catch {
            relaunchErrorMessage = error.localizedDescription
        }
    }

    /// What a grant back while Rebrab ran still needs, or nil. Nothing beside a warning that stops everything.
    static func relaunchMessage(banner: LayoutBanner?, notices: PermissionNotices) -> LocalizedStringResource? {
        guard banner != .deniedBySystem, banner != .accessibilityOff else { return nil }
        if notices.regainNeedsRelaunch {
            return "Accessibility is back, but some apps still won't let \(Constants.displayName) read their menu bar items. A relaunch asks them again."
        }
        if notices.screenRecordingPendingRelaunch {
            return "Screen Recording is back. Relaunch \(Constants.displayName) so menu bar pictures work again."
        }
        return nil
    }

    /// Format warning names as a localized list with singular/plural sentences for subject agreement.
    static func outOfReachMessage(for bundleIDs: Set<String>) -> LocalizedStringResource {
        let names = LayoutBanner.appNames(for: bundleIDs)
        return bundleIDs.count == 1
            ? "\(names) is running, but \(Constants.displayName) can't see its menu bar items, so it can't hide or arrange them. If its icon is missing from the menu bar too, quit and reopen \(names). Otherwise, relaunch \(Constants.displayName)."
            : "\(names) are running, but \(Constants.displayName) can't see their menu bar items, so it can't hide or arrange them. If their icons are missing from the menu bar too, quit and reopen them. Otherwise, relaunch \(Constants.displayName)."
    }
}
