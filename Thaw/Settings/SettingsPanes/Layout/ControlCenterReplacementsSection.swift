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
/// Only the four Control Center modules are offered. macOS never hides Time Machine or the Input menu (L2), so
/// replacing either would add a second icon beside the original; their old settings are left unread
/// (SystemExtraTakeoverNotice).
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
            Toggle(isOn: $settings.controlCenterReplacements.isOn) {
                HStack(spacing: ThawSpacing.compact) {
                    Text("Replace Control Center items")
                        .settingsSearchAnchor("layout.replaceControlCenterItems")
                    ThawBadge.beta
                }
            }
            .annotation(
                """
                Puts a \(Constants.displayName) icon in place of each item you choose below. It does \
                the same things as the original, and you can move or hide it like any other item. \
                Turn this off to bring the originals back.
                """
            )
            FocusStandInNotice(settings: settings, focusShownInControlCenter: FocusStandInNotice.focusShownInControlCenter())
            if settings.controlCenterReplacements.isOn {
                ForEach(ControlCenterReplacements.listed, id: \.self) { item in
                    Toggle(Self.name(of: item), isOn: Binding(
                        get: { settings.controlCenterReplacements.isReplaced(item) },
                        set: { settings.controlCenterReplacements.setReplaced(item, $0) }
                    ))
                    .toggleStyle(.thawCheckbox)
                }
            }
            if let notice = SystemExtraTakeoverNotice.text(isListShown: settings.controlCenterReplacements.isOn) {
                takeoverNotice(notice)
            }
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

/// What Layout says about the Apple items it doesn't replace (MB-SEC-020, 021). macOS never hides Time Machine or
/// the Input menu (L2), so a replacement would put a second icon beside the original. Shown under the list, where
/// someone looking for either would expect it.
nonisolated enum SystemExtraTakeoverNotice {
    static func text(isListShown: Bool) -> String? {
        guard isListShown else { return nil }
        let arrow = Constants.menuArrow
        return String(localized: "Time Machine and the Input menu aren’t listed: macOS never hides them, so a replacement would add a second icon. To remove Time Machine, turn it off in System Settings \(arrow) Menu Bar. To remove the Input menu, turn off “Show Input menu in menu bar” in System Settings \(arrow) Keyboard \(arrow) Text Input.")
    }
}
