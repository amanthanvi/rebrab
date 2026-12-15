//
//  SystemSwitchWarning.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import ThawUI

/// Layout's warning while running apps are switched off in System Settings › Menu Bar (MB-SEC-023).
/// Each app's warning can be dismissed for good; Troubleshooting's checklist still lists it.
struct SystemSwitchWarning: View {
    let names: [String]
    var dismissals = SystemSwitchDismissals.shared

    var body: some View {
        VStack(alignment: .leading, spacing: ThawSpacing.tight) {
            SettingsWarningPill(
                title: "Switched off in System Settings",
                message: Self.message(naming: names),
                systemImage: "menubar.rectangle",
                tint: .orange,
                actionTitle: "Open System Settings",
                action: {
                    if let url = SystemSwitchWatch.settingsURL { NSWorkspace.shared.open(url) }
                }
            )
            dismissControl
                .font(.subheadline)
        }
    }

    /// One button for one app; for several, a menu that dismisses one app or all of them.
    @ViewBuilder private var dismissControl: some View {
        if names.count == 1, let name = names.first {
            Button("Don’t warn about \(name) again") { dismissals.dismiss([name]) }
                .buttonStyle(.link)
        } else if names.count > 1 {
            Menu("Don’t warn again about…") {
                ForEach(names, id: \.self) { name in
                    Button(name) { dismissals.dismiss([name]) }
                }
                Divider()
                Button("All of Them") { dismissals.dismiss(names) }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
    }

    static func message(naming names: [String]) -> LocalizedStringResource {
        let list = names.formatted(.list(type: .and))
        return "macOS keeps \(list) off the menu bar, so \(Constants.displayName) can’t show or move their items. Turn them on in System Settings \(Constants.menuArrow) Menu Bar."
    }
}

/// The apps whose switched-off warning someone dismissed in Layout, kept by name, since SystemSwitchWatch reports
/// names. A dismissal holds until it is cleared from the defaults; a newly switched-off app still warns.
@MainActor
@Observable
final class SystemSwitchDismissals {
    static let shared = SystemSwitchDismissals()
    static let key = "LayoutBanner.dismissedSwitchedOffApps"

    @ObservationIgnored private let store: UserDefaults
    private(set) var names: Set<String>

    init(store: UserDefaults = Defaults.store) {
        self.store = store
        names = Set(store.stringArray(forKey: Self.key) ?? [])
    }

    func dismiss(_ dismissed: [String]) {
        let updated = names.union(dismissed)
        guard updated != names else { return }
        names = updated
        store.set(updated.sorted(), forKey: Self.key)
    }

    /// The switched-off apps still to warn about, in the order given.
    func shown(_ switchedOff: [String]) -> [String] {
        switchedOff.filter { !names.contains($0) }
    }
}

/// Keeps a Layout pane's list of running apps switched off in System Settings current (SystemSwitchWatch), leaving
/// out the apps whose warning was dismissed, and updates it as soon as one is.
struct SystemSwitchSync: ViewModifier {
    var dismissals = SystemSwitchDismissals.shared
    let sync: ([String]) -> Void
    @State private var switchedOff: [String] = []

    func body(content: Content) -> some View {
        content.task {
            for await names in SystemSwitchWatch.switchedOffNames() {
                switchedOff = names
                sync(dismissals.shown(names))
            }
        }
        .onChange(of: dismissals.names) {
            sync(dismissals.shown(switchedOff))
        }
    }
}
