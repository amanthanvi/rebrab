//
//  RevealLockSection.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import SwiftUI
import ThawUI

/// The Privacy pane's switches for the reveal lock (MB-SEC-056). Turning a lock off asks for Touch ID
/// or the password whenever macOS can ask; when it can't, nothing could check it, so it goes off.
struct RevealLockSection: View {
    @Environment(AppState.self) private var appState
    @AppStorage(RevealGate.Settings.hiddenKey) private var locksHidden = false
    @AppStorage(RevealGate.Settings.alwaysHiddenKey) private var locksAlwaysHidden = false
    @AppStorage(NotificationCenterActivation.bridgeDisabledKey) private var disablesClockBridge = false
    /// While a switch waits for the app, or for the dialog turning a lock off raises.
    @State private var isTurningOff = false

    var body: some View {
        let gate = appState.menuBarManager.revealGate
        let canAsk = gate.evaluator.canAuthenticate()
        let credential = gate.evaluator.offersTouchID() ? String(localized: "Touch ID or your password") : String(localized: "your password")
        ThawSection("Reveal lock") {
            Toggle(isOn: binding(.hidden, isOn: locksHidden, gate: gate, canAsk: canAsk)) {
                Text("Ask for \(credential) to show Hidden")
                    .settingsSearchAnchor("privacy.revealLockHidden")
            }
            .disabled(isTurningOff || (!locksHidden && !canAsk))
            Toggle(isOn: binding(.alwaysHidden, isOn: locksAlwaysHidden, gate: gate, canAsk: canAsk)) {
                Text("Ask for \(credential) to show Always Hidden")
                    .settingsSearchAnchor("privacy.revealLockAlwaysHidden")
            }
            .disabled(isTurningOff || (!locksAlwaysHidden && !canAsk))
            .annotation {
                Text(Self.note(canAsk: canAsk))
            }
            Toggle("Allow Notification Center while hiding items", isOn: Binding(
                get: { !disablesClockBridge },
                set: { disablesClockBridge = !$0 }
            ))
            .settingsSearchAnchor("privacy.notificationCenterBridge")
            .onChange(of: disablesClockBridge) { appState.hidEventManager.notificationCenterPreferenceChanged() }
            .annotation {
                Text("In Standard, opening or closing Notification Center can expose hidden items for several seconds, including locked items. Turn this off to keep them hidden. The clock and keyboard shortcut may then stop opening Notification Center, as they can in Zen.")
            }
            let unprotectable = unprotectableApps(gate: gate)
            if !unprotectable.isEmpty {
                Text("These apps have items in a shown section, so their locked items can show: \(unprotectable.joined(separator: ", "))")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The apps with an item in a section a lock is on for and an item in Visible: hiding is per app, so the lock can't
    /// keep their locked items off the bar.
    private func unprotectableApps(gate: RevealGate) -> [String] {
        gate.unprotectableApps().map { bundle in
            NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first?.localizedName ?? bundle
        }
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func note(canAsk: Bool) -> LocalizedStringResource {
        canAsk
            ? "An unlock ends when you hide the section, after 5 minutes, or when the Mac locks or sleeps. Clicks, shortcuts, swaps and links can ask for an unlock. Hovering, scrolling and triggers can’t unlock a section. Search, Layout and Shortcuts omit locked items. Items from the same app can appear together. Anyone using your unlocked Mac can quit Rebrab or change the layout. Profiles, triggers and restores can move items out of a locked section. Saved profiles, backups and diagnostics can include locked items."
            : "macOS can’t ask for Touch ID or a password on this Mac now, so a lock can’t be turned on, and one that’s on can be turned off without asking."
    }

    private func binding(_ section: MenuBarSectionName, isOn: Bool, gate: RevealGate, canAsk: Bool) -> Binding<Bool> {
        Binding(
            get: { isOn },
            set: { wantsOn in
                guard !wantsOn || canAsk else { return }
                isTurningOff = true
                Task {
                    _ = await RevealLockSettingsLink.change(wantsOn, section, gate: gate)
                    isTurningOff = false
                }
            }
        )
    }
}
