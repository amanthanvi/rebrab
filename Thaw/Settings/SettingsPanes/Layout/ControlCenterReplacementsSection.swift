//
//  ControlCenterReplacementsSection.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

/// The replacement settings as Layout's one switch and its list.
///
/// Only four Control Center modules use replacement icons. Per-app manages originals directly.
struct ControlCenterReplacements: Equatable {
    var modules: Bool
    /// The Control Center modules left as Apple's own while modules is on.
    var skipped: Set<SystemExtraStandIn> = []

    /// The four Control Center modules one switch covers.
    static let moduleItems: [SystemExtraStandIn] = [.focus, .airDrop, .nowPlaying, .userSwitcher]

    /// Every item the list offers, in the order it shows them.
    static let listed: [SystemExtraStandIn] = moduleItems

    var isOn: Bool {
        get { Self.listed.contains { isReplaced($0) } }
        set {
            modules = newValue
            skipped = []
        }
    }

    func isReplaced(_ item: SystemExtraStandIn) -> Bool {
        switch item {
        case .timeMachine, .textInput, .timer, .space: false
        case .focus, .airDrop, .nowPlaying, .userSwitcher: modules && !skipped.contains(item)
        }
    }

    /// Replaces one item or gives it back. Leaving all four modules out
    /// turns the modules setting off, so turning the switch on again starts
    /// from all of them.
    mutating func setReplaced(_ item: SystemExtraStandIn, _ replaced: Bool) {
        switch item {
        case .timeMachine, .textInput, .timer, .space:
            break
        case .focus, .airDrop, .nowPlaying, .userSwitcher:
            if replaced {
                if !modules {
                    modules = true
                    skipped = Set(Self.moduleItems)
                }
                skipped.remove(item)
            } else {
                skipped.insert(item)
            }
            if skipped.isSuperset(of: Self.moduleItems) {
                modules = false
                skipped = []
            }
        }
    }
}

extension LayoutSettings {
    var controlCenterReplacements: ControlCenterReplacements {
        get {
            ControlCenterReplacements(
                modules: enableModuleStandIns,
                skipped: Set(skippedModuleStandIns.compactMap(SystemExtraStandIn.init(rawValue:)))
            )
        }
        set {
            enableModuleStandIns = newValue.modules
            skippedModuleStandIns = Set(newValue.skipped.map(\.rawValue))
        }
    }
}

/// One switch for the Apple items Rebrab can stand in for: the four Control Center modules macOS hides together.
/// While it is on, a list under it picks which ones are replaced, and a notice says why Time Machine and the Input
/// menu aren't among them.
struct ControlCenterReplacementsSection: View {
    @Bindable var settings: LayoutSettings
    @Environment(AppState.self) private var appState

    var body: some View {
        ThawSection {
            Text("Apple’s items")
        } content: {
            standardAppleItems
            Toggle("Manage Apple items in Per-app", isOn: $settings.enablePerAppAppleItems)
                .settingsSearchAnchor("layout.perAppAppleItems")
                .disabled(!settings.enableNativeAppHiding)
                .annotation {
                    if settings.enableNativeAppHiding {
                        Text("Allow \(Constants.displayName) to change the Menu Bar switches for Siri, Spotlight, Time Machine, Weather, VPN and the Input menu. Move their icons to Hidden or Always Hidden to hide them. Turning this off restores unlocked items.")
                        Text("Changes persist after quitting. Use Restore Original Layout and Quit before removing \(Constants.displayName).")
                    } else {
                        Text("Choose Per-app in Layout › Options to hide Siri, Spotlight, Time Machine, Weather, VPN and the Input menu individually.")
                    }
                    Text("Some switches stay off while a lock is on or Standard can’t hide the icon. To restore one, unlock its section in Layout, select the icon and choose Move to Visible.")
                }
            Toggle(isOn: $settings.controlCenterReplacements.isOn) {
                HStack(spacing: ThawSpacing.compact) {
                    Text("Replace Control Center items")
                        .settingsSearchAnchor("layout.replaceControlCenterItems")
                    ThawBadge.beta
                }
            }
            .disabled(settings.enableNativeAppHiding)
            .annotation(
                """
                Only available with Standard hiding. Puts a \(Constants.displayName) icon in place of each item you choose below. It does \
                the same things as the original, and you can move or hide it like any other item. \
                Turn this off to bring the originals back.
                """
            )
            if !settings.enableNativeAppHiding {
                FocusStandInNotice(settings: settings, focusShownInControlCenter: FocusStandInNotice.focusShownInControlCenter())
            }
            if !settings.enableNativeAppHiding, settings.controlCenterReplacements.isOn {
                ForEach(ControlCenterReplacements.listed, id: \.self) { item in
                    Toggle(Self.name(of: item), isOn: Binding(
                        get: { settings.controlCenterReplacements.isReplaced(item) },
                        set: { settings.controlCenterReplacements.setReplaced(item, $0) }
                    ))
                    .toggleStyle(.thawCheckbox)
                }
            }
            if !settings.enableNativeAppHiding, let notice = SystemExtraTakeoverNotice.text(isListShown: settings.controlCenterReplacements.isOn) {
                takeoverNotice(notice)
            }
            LiveActivitiesNote()
        }
    }

    @ViewBuilder private var standardAppleItems: some View {
        Toggle("Manage Apple items in Standard", isOn: $settings.enableStandardAppleItems)
            .settingsSearchAnchor("layout.standardAppleItems")
            .disabled(settings.enableNativeAppHiding)
            .annotation {
                Text("Allow \(Constants.displayName) to change the Menu Bar switches for Time Machine, Siri and Weather when you move them to Hidden or Always Hidden. Opening an item restores its switch until the menu closes. Moving it to Visible or quitting restores the original setting.")
                Text("Requires Control Center access. Turning this off restores unlocked items. If access is lost, grant it again to finish restoring the switches.")
            }
        if !settings.enableNativeAppHiding, settings.enableStandardAppleItems {
            if !appState.permissions.controlCenterAppList.hasPermission {
                Button("Grant Access…") { MenuBarControlStatus.requestTrackedGrant(via: appState.permissions) }
                    .buttonStyle(.settingsGlass)
            }
            Button("Open Menu Bar Settings") { Constants.openMenuBarSystemSettings() }
                .buttonStyle(.settingsGlass)
                .annotation("If macOS doesn’t identify Time Machine separately from VPN, its original icon stays on the menu bar. You can change it in System Settings.")
        }
    }

    private static func name(of item: SystemExtraStandIn) -> LocalizedStringKey {
        switch item {
        case .focus: "Focus"
        case .airDrop: "AirDrop"
        case .nowPlaying: "Now Playing"
        case .userSwitcher: "Fast User Switching"
        case .timeMachine: "Time Machine"
        case .textInput: "Input menu"
        case .timer: "Timer"
        case .space: "Space"
        }
    }

    /// Says why Time Machine and the Input menu aren't in the list (SystemExtraTakeoverNotice).
    private func takeoverNotice(_ text: String) -> some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: "info.circle")
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }
}

/// Why Time Machine and the Input menu keep their original icons (MB-SEC-020, 021).
nonisolated enum SystemExtraTakeoverNotice {
    static func text(isListShown: Bool) -> String? {
        guard isListShown else { return nil }
        let arrow = Constants.menuArrow
        return String(localized: "Time Machine and the Input menu use Apple’s icons. You can manage Time Machine in either hiding method and the Input menu in Per-app. To change them yourself, open System Settings \(arrow) Menu Bar for Time Machine or Keyboard \(arrow) Text Input for the Input menu.")
    }
}
