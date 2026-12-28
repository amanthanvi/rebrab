//
//  TriggerEditor.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import ThawUI
import TriggersCore
import UniformTypeIdentifiers

/// Edits one trigger: when it acts, what it does, and how long the condition has to hold first.
struct TriggerEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var draft: TriggerDraft
    let manager: TriggersManager
    let itemSource: ThawItemSource
    let profileSource: ThawProfileSource
    @State private var isChoosingApp = false
    @State private var itemQuery = ""
    @State private var errorMessage: String?
    @State private var testRun: TriggerTestRun?

    var body: some View {
        VStack(alignment: .leading, spacing: ThawSpacing.inset) {
            Text("Trigger")
                .font(ThawType.display)
                .accessibilityAddTraits(.isHeader)
            Form {
                ThawSection("Name") {
                    TextField("Name", text: $draft.name, prompt: Text("Optional"))
                        .accessibilityLabel("Trigger name")
                }
                whenSection
                permissionSection
                RightNowSection(draft: draft, manager: manager, testRun: $testRun)
                thenSection
                TimingSection(draft: $draft)
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save Trigger") {
                    if manager.save(draft.trigger) {
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!draft.isValid)
            }
        }
        .padding(20)
        .frame(minWidth: 520, idealWidth: 560, minHeight: 520, idealHeight: 680)
        .onAppear {
            itemSource.refresh()
            profileSource.refresh()
            manager.previewSources(for: draft.condition)
        }
        // Right Now reads what the condition being edited needs while the editor is open, and nothing after.
        .onChange(of: draft.condition) { manager.previewSources(for: draft.condition) }
        .onDisappear { manager.previewSources(for: nil) }
        .alert("Choose App", isPresented: Binding(get: { errorMessage != nil }, set: {
            if !$0 {
                errorMessage = nil
            }
        })) {} message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: When

    private var whenSection: some View {
        ThawSection("When") {
            if draft.rows.count > 1 {
                Picker("Combine", selection: $draft.combine) {
                    Text("All of these").tag(TriggerDraft.Combine.all)
                    Text("Any of these").tag(TriggerDraft.Combine.any)
                }
                .accessibilityLabel("How the conditions combine")
            }
            ForEach($draft.rows) { $row in
                ConditionRowEditor(
                    row: $row,
                    manager: manager,
                    itemSource: itemSource,
                    canRemove: draft.rows.count > 1,
                    remove: { draft.rows.removeAll { $0.id == row.id } }
                )
            }
            Menu("Add Condition") {
                ForEach(ConditionKind.allCases) { kind in
                    Button(kind.title) { draft.rows.append(.init(condition: kind.condition)) }
                }
            }
            .accessibilityLabel("Add another condition")
        }
    }

    @ViewBuilder
    private var permissionSection: some View {
        let needed = draft.requiredPermissions.sorted { $0.rawValue < $1.rawValue }
        if !needed.isEmpty {
            ThawSection {
                Text("Permission")
                    .font(ThawType.heading)
                    .accessibilityAddTraits(.isHeader)
                ForEach(needed, id: \.self) { permission in
                    Text(permission.reason)
                    PermissionRow(permission: permission, state: manager.permissionState(permission), triggerTitle: draft.trigger.title())
                }
            } footer: {
                Text("Rebrab asks when you save this trigger, and not before. Without it the trigger waits and does nothing.")
            }
        }
    }

    // MARK: Then

    private var thenSection: some View {
        ThawSection("Then") {
            Toggle("Show the hidden section", isOn: $draft.showHiddenSection)
            ControlRow(title: "Show an app's menu bar items") {
                Text(draft.app?.name ?? String(localized: "None"))
                    .foregroundStyle(ThawInk.supporting)
                Button("Choose App") { isChoosingApp = true }
                    .accessibilityLabel("Choose an app whose menu bar items to show")
                if draft.app != nil {
                    Button("Clear") { draft.app = nil }
                        .accessibilityLabel("Clear the chosen app")
                }
            }
            // Open when the trigger already shows chosen items, so they're in view.
            ChosenItemsDisclosure(startsExpanded: !draft.items.isEmpty) {
                let choices = TriggerItemChoices(itemSource.items, including: draft.items)
                if let problem = itemSource.problem {
                    Text(problem).foregroundStyle(.orange)
                } else if choices.targets.isEmpty {
                    Text("Launch an app with a menu bar item to make it available here.")
                }
                if !choices.targets.isEmpty {
                    TextField("Find an item", text: $itemQuery)
                        .accessibilityLabel("Filter menu bar items")
                }
                ForEach(choices.matching(itemQuery)) { target in
                    Toggle(choices.label(for: target), isOn: itemBinding(target))
                        .accessibilityLabel("Show item \(choices.label(for: target))")
                }
                Button("Refresh") { itemSource.refresh() }
                    .accessibilityLabel("Refresh the list of menu bar items")
            }
            Picker("Switch profile", selection: profileSelection) {
                Text("Don't switch").tag(UUID?.none)
                ForEach(profileChoices, id: \.id) { profile in
                    Text(profile.name).tag(UUID?.some(profile.id))
                }
            }
            .accessibilityLabel("Profile to switch to")
            if draft.profile != nil {
                Toggle("Switch back when the condition ends", isOn: $draft.restorePrevious)
            }
            if let problem = profileSource.problem {
                Text(problem).foregroundStyle(.orange)
            }
        }
        .fileImporter(isPresented: $isChoosingApp, allowedContentTypes: [.application]) { result in
            if let chosen = TriggerAppPicker.read(result, onError: { errorMessage = $0 }) {
                draft.app = chosen
            }
        }
    }

    private func itemBinding(_ target: ItemTarget) -> Binding<Bool> {
        Binding(
            get: { draft.items.contains { $0.id == target.id } },
            set: { selected in
                draft.items.removeAll { $0.id == target.id }
                if selected {
                    draft.items.append(target)
                }
            }
        )
    }

    private var profileChoices: [TriggersManager.ProfileChoice] {
        var choices = profileSource.profiles.map { TriggersManager.ProfileChoice(id: $0.id, name: $0.name) }
        if let chosen = draft.profile, !choices.contains(where: { $0.id == chosen.id }) {
            choices.append(chosen)
        }
        return choices
    }

    private var profileSelection: Binding<UUID?> {
        Binding(
            get: { draft.profile?.id },
            set: { id in
                draft.profile = id.flatMap { id in profileChoices.first { $0.id == id } }
            }
        )
    }
}

/// Reads the app a file picker returned, as a bundle identity and name.
enum TriggerAppPicker {
    @MainActor
    static func read(_ result: Result<URL, Error>, onError: (String) -> Void) -> AppCondition? {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            guard let bundle = Bundle(url: url), let bundleID = bundle.bundleIdentifier else {
                onError(String(localized: "Choose an application with a bundle identifier."))
                return nil
            }
            return AppCondition(bundleID: bundleID, name: AppCondition.displayName(finderName: FileManager.default.displayName(atPath: url.path)))
        } catch {
            onError(String(localized: "The app could not be selected. Try again."))
            return nil
        }
    }
}
