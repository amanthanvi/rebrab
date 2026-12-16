//
//  TriggersView.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import ThawUI
import TriggersCore

/// The Triggers module's window: every trigger, what it is waiting for, and what each permission is doing.
struct TriggersView: View {
    @Bindable var manager: TriggersManager
    let itemSource: ThawItemSource
    let profileSource: ThawProfileSource
    @State private var editing: TriggerDraft?
    @State private var pendingRemoval: Trigger?
    @State private var isResetting = false

    var body: some View {
        Form {
            ThawSection {
                ControlRow(
                    title: "Do something when something happens",
                    detail: "Show items, open the hidden section or switch profile on battery, power, Wi-Fi, place, time, dates, displays, apps, Focus, a script, backups, screen size or sharing, camera or microphone, VPN, sound output or Low Power Mode."
                ) {
                    Button("Add Trigger") { editing = TriggerDraft() }
                        .disabled(!manager.canEdit)
                        .accessibilityLabel("Add a trigger")
                }
            } footer: {
                Text("When two triggers switch profile at once, the one higher in the list wins. A profile you pick yourself is never switched back over.")
            }

            AllTriggersSection(manager: manager, profileSource: profileSource)

            if !manager.canEdit {
                ThawSection("Saved triggers unavailable") {
                    Text("Saved triggers could not be read and have not been changed. Resetting removes your triggers and nothing else.")
                    Button("Reset Triggers", role: .destructive) { isResetting = true }
                }
            } else if manager.triggers.isEmpty {
                ThawSection {
                    Text("No triggers yet.")
                        .foregroundStyle(ThawInk.supporting)
                }
            } else {
                ForEach(Array(manager.triggers.enumerated()), id: \.element.id) { index, trigger in
                    TriggerRow(
                        manager: manager,
                        trigger: trigger,
                        isFirst: index == 0,
                        isLast: index == manager.triggers.count - 1,
                        edit: { editing = TriggerDraft(trigger) },
                        remove: { pendingRemoval = trigger }
                    )
                }
            }

            ActivitySection(manager: manager)
        }
        .formStyle(.grouped)
        .frame(minWidth: 520, minHeight: 420)
        .sheet(item: $editing) { draft in
            TriggerEditor(draft: draft, manager: manager, itemSource: itemSource, profileSource: profileSource)
        }
        .confirmationDialog(
            "Remove this trigger?",
            isPresented: Binding(get: { pendingRemoval != nil }, set: {
                if !$0 {
                    pendingRemoval = nil
                }
            }),
            titleVisibility: .visible
        ) {
            Button("Remove Trigger", role: .destructive) {
                if let trigger = pendingRemoval {
                    manager.remove(id: trigger.id)
                }
                pendingRemoval = nil
            }
        } message: {
            Text("What it shows follows the saved layout again unless another trigger still shows it.")
        }
        .confirmationDialog("Reset all triggers?", isPresented: $isResetting, titleVisibility: .visible) {
            Button("Reset Triggers", role: .destructive) { manager.reset() }
        }
        .alert("Triggers", isPresented: Binding(
            get: { manager.errorMessage != nil },
            set: {
                if !$0 {
                    manager.errorMessage = nil
                }
            }
        )) {} message: {
            Text(manager.errorMessage ?? "")
        }
    }
}

/// One trigger in the list: whether it is on, what it is doing now, and what it needs from macOS.
private struct TriggerRow: View {
    let manager: TriggersManager
    let trigger: Trigger
    let isFirst: Bool
    let isLast: Bool
    let edit: () -> Void
    let remove: () -> Void

    private var status: TriggerStatus {
        manager.statuses[trigger.id] ?? (trigger.isEnabled ? .unknown : .disabled)
    }

    var body: some View {
        ThawSection {
            Toggle(isOn: Binding(get: { trigger.isEnabled }, set: { manager.setEnabled($0, id: trigger.id) })) {
                Text(trigger.title())
                Text(trigger.actionSummary)
                    .foregroundStyle(ThawInk.supporting)
            }
            .accessibilityLabel("Trigger: \(trigger.title())")
            .accessibilityValue(trigger.isEnabled ? "On" : "Off")
            if !trigger.name.isEmpty {
                Text(trigger.condition.summary())
                    .font(ThawType.caption)
                    .foregroundStyle(ThawInk.supporting)
            }
            if let timing = trigger.timingSummary {
                Text(timing)
                    .font(ThawType.caption)
                    .foregroundStyle(ThawInk.supporting)
            }
            LabeledContent("Now") {
                if trigger.isEnabled, manager.areTriggersOn, manager.isPausedForZen {
                    Text("Paused for Zen Mode")
                } else if trigger.isEnabled, manager.areTriggersOn, manager.waitingForHost {
                    Text("Waiting for Rebrab")
                } else {
                    StatusBadge(status: status)
                }
            }
            if trigger.condition.scripts.contains(where: { !$0.hasCurrentSelection }) {
                Text("Script paused. Edit this trigger to choose the file again.")
                    .font(ThawType.caption)
                    .foregroundStyle(.orange)
            }
            ForEach(trigger.requiredPermissions.sorted { $0.rawValue < $1.rawValue }, id: \.self) { permission in
                PermissionRow(permission: permission, state: manager.permissionState(permission), triggerTitle: trigger.title())
            }
            if manager.profileOverrideOwner == trigger.id {
                Button("End Override") { manager.endProfileOverride(of: trigger.id) }
                    .accessibilityLabel("End override: \(trigger.title())")
                    .help("Switch back to the profile from before now. The trigger leaves yours alone until its condition ends.")
            }
            HStack {
                if let choice = manager.runChoices.first(where: { $0.id == trigger.id }) {
                    Button("Run Now") { manager.runNow(choice) }
                        .help("Run the actions now. A timed reveal uses its saved duration. Otherwise the condition counts as met for 10 seconds.")
                        .accessibilityLabel("Run trigger now, \(trigger.title())")
                }
                Button("Edit", action: edit)
                    .accessibilityLabel("Edit trigger: \(trigger.title())")
                Button("Remove", role: .destructive, action: remove)
                    .accessibilityLabel("Remove trigger: \(trigger.title())")
                Spacer()
                Button {
                    manager.move(fromOffsets: [index], toOffset: index - 1)
                } label: {
                    Image(systemName: "arrow.up")
                }
                .disabled(isFirst)
                .accessibilityLabel("Move trigger up: \(trigger.title())")
                .help("Move up. A trigger higher in the list wins when two switch profile.")
                Button {
                    manager.move(fromOffsets: [index], toOffset: index + 2)
                } label: {
                    Image(systemName: "arrow.down")
                }
                .disabled(isLast)
                .accessibilityLabel("Move trigger down: \(trigger.title())")
                .help("Move down")
            }
        }
    }

    private var index: Int {
        manager.triggers.firstIndex { $0.id == trigger.id } ?? 0
    }
}

private struct StatusBadge: View {
    let status: TriggerStatus

    var body: some View {
        ThawBadge(LocalizedStringResource(stringLiteral: text), tone: tone)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
    }

    private var text: String {
        switch status {
        case .disabled: String(localized: "Off")
        case let .needsPermission(permission, _): String(localized: "Needs \(permission.title)")
        case .notMet: String(localized: "Waiting for the condition")
        case .unknown: String(localized: "Can't tell yet")
        case .scriptFailed: String(localized: "Script failed")
        case .starting: String(localized: "Starting")
        case .coolingDown: String(localized: "Cooling down")
        case .holding: String(localized: "Still showing")
        case .allOff: String(localized: "All triggers are off")
        case .active: String(localized: "Active")
        case .yieldedToYou: String(localized: "Active, your profile left alone")
        }
    }

    private var tone: ThawBadge.Tone {
        switch status {
        case .active, .yieldedToYou: .tinted(.green)
        case .starting, .coolingDown: .tinted(.accentColor)
        case .holding: .tinted(.green)
        case .needsPermission, .scriptFailed: .tinted(.orange)
        case .disabled, .notMet, .unknown, .allOff: .neutral
        }
    }
}

/// A permission a trigger needs and where it stands, with a way to fix a refusal.
struct PermissionRow: View {
    let permission: TriggerPermission
    let state: PermissionState
    let triggerTitle: String

    var body: some View {
        ControlRow(title: "\(permission.title) access") {
            Text(state.title)
                .foregroundStyle(state == .granted ? ThawInk.supporting : Color.orange)
                .accessibilityLabel("\(permission.title) access for \(triggerTitle): \(state.title)")
            if state == .denied {
                Button("Open System Settings") { Self.openSettings(permission) }
                    .accessibilityLabel("Open System Settings for \(permission.title)")
            }
        }
    }

    static func openSettings(_ permission: TriggerPermission) {
        let pane = switch permission {
        case .location: "Privacy_LocationServices"
        case .focus: "Privacy_Focus"
        case .bluetooth: "Privacy_Bluetooth"
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}
