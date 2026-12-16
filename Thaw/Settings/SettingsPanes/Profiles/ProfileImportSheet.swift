//
//  ProfileImportSheet.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import ThawUI

/// "Import from another menu bar app": pick a source, see what would come in and what
/// would not, then add the profiles. Nothing is written until Import is chosen, and the
/// other app's own files and preferences are only read.
struct ProfileImportSheet: View {
    @Bindable var model: ProfileImportModel
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: ThawSpacing.gutter) {
            switch model.stage {
            case .choosing:
                ProfileImportChooser(model: model)
            case let .preview(preview):
                ProfileImportPreviewView(preview: preview)
            case .applying:
                ProgressView("Adding profiles…")
                    .accessibilityLabel("Adding profiles")
            case .unconfirmed:
                Label(ProfileImportCompletion.unconfirmedMessage, systemImage: "exclamationmark.triangle")
                    .textSelection(.enabled)
            case let .done(count, triggers, note):
                doneView(count: count, triggerCount: triggers, note: note)
            }

            if let error = model.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
                    .accessibilityLabel("Error: \(error)")
            }

            buttons
        }
        .padding(20)
        .frame(minWidth: 520, minHeight: 320)
    }

    private func doneView(count: Int, triggerCount: Int, note: String?) -> some View {
        VStack(alignment: .leading, spacing: ThawSpacing.tight) {
            Group {
                if note == nil {
                    Label("Import complete", systemImage: "checkmark.circle")
                } else {
                    Label("Import finished with warnings", systemImage: "exclamationmark.triangle")
                }
            }
            .font(ThawType.heading)
            if count > 0 {
                Text(Self.doneMessage(count: count))
                    .foregroundStyle(ThawInk.supporting)
            }
            if triggerCount > 0 {
                Text("^[\(triggerCount) trigger](inflect: true) added switched off. Review each one in Rebrab's Triggers before turning it on. While the Triggers module is off or can't read its triggers, they wait and appear once it can.")
                    .foregroundStyle(ThawInk.supporting)
            }
            if let note {
                Text(note)
                    .foregroundStyle(ThawInk.supporting)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// Where the new profiles are and the control that applies one: each row's Apply button in Settings › Profiles.
    /// The sheet has no Apply of its own, and in onboarding the profile list isn't on screen, so it names the place.
    static func doneMessage(count: Int) -> AttributedString {
        AttributedString(localized: "^[\(count) profile](inflect: true) added to Settings › Profiles. To use one, click Apply beside its name.")
    }

    private var buttons: some View {
        HStack {
            if case .preview = model.stage {
                Button("Back") { model.goBack() }
                    .buttonStyle(.settingsGlass)
                    .accessibilityLabel("Back to the list of apps")
            }
            Spacer()
            switch model.stage {
            case .choosing:
                Button("Cancel", action: dismiss)
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.settingsGlass)
                    .accessibilityLabel("Cancel import")
            case let .preview(preview):
                Button("Cancel", action: dismiss)
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.settingsGlass)
                    .accessibilityLabel("Cancel import")
                Button("Import") { model.apply() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.thawProminent)
                    .disabled(!preview.canApply)
                    .accessibilityLabel(preview.importLabel)
                    .accessibilityHint(preview.importHint)
            case .applying:
                Button("Cancel", action: dismiss)
                    .buttonStyle(.settingsGlass)
                    .disabled(true)
            case .done, .unconfirmed:
                Button("Done", action: dismiss)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.thawProminent)
                    .accessibilityLabel("Close the import sheet")
            }
        }
    }
}

// MARK: - Choosing a source

private struct ProfileImportChooser: View {
    @Bindable var model: ProfileImportModel

    var body: some View {
        VStack(alignment: .leading, spacing: ThawSpacing.gutter) {
            VStack(alignment: .leading, spacing: ThawSpacing.tight) {
                Text("Import from another menu bar app")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Choose the app to bring your setup in from. You will see what comes in, and what doesn’t, before anything is added. Rebrab only reads the other app’s settings; it never changes them.")
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(ThawInk.supporting)
            }

            VStack(spacing: ThawSpacing.inset) {
                ForEach(MenuBarAppImportSource.allCases) { source in
                    ProfileImportSourceRow(model: model, source: source)
                }
            }
        }
    }
}

private struct ProfileImportSourceRow: View {
    @Bindable var model: ProfileImportModel
    let source: MenuBarAppImportSource

    private var detection: MenuBarAppImportReader.Detection {
        model.detection(for: source)
    }

    var body: some View {
        HStack(spacing: ThawSpacing.base) {
            VStack(alignment: .leading, spacing: ThawSpacing.hairline) {
                Text(verbatim: source.displayName)
                    .font(ThawType.body)
                Text(status)
                    .font(ThawType.caption)
                    .foregroundStyle(ThawInk.supporting)
            }
            .accessibilityElement(children: .combine)
            Spacer()
            if MenuBarAppImportReader.readsInstalled(source) {
                Button("Read from This Mac") { model.chooseInstalled(source) }
                    .buttonStyle(.settingsGlass)
                    .disabled(!detection.canReadInstalled || !model.isReady)
                    .accessibilityLabel("Read \(source.displayName) settings from this Mac")
            }
            Button("Choose File…") { model.chooseFile(for: source) }
                .buttonStyle(.settingsGlass)
                .disabled(!model.isReady)
                .accessibilityLabel("Choose a \(source.displayName) file")
                .accessibilityHint(fileHint)
        }
    }

    private var status: String {
        switch source {
        case .saneBar:
            String(localized: "Export from SaneBar’s settings, then choose the file.")
        case .thaw where detection.hasSettings:
            String(localized: "Found on this Mac with \(detection.savedProfileCount ?? 0) saved profiles.")
        case .thaw where detection.appInstalled:
            String(localized: "Found on this Mac, with no saved profiles. Export one from Thaw’s Profiles page, then choose the file.")
        case _ where detection.hasSettings:
            String(localized: "Found on this Mac.")
        case _ where detection.appInstalled:
            String(localized: "Found on this Mac, with no settings Rebrab can read. Choose an exported file instead.")
        default:
            String(localized: "Not found on this Mac. You can still choose an exported file.")
        }
    }

    private var fileHint: String {
        switch source {
        case .bartender7: String(localized: "A Bartender configuration file, or a copy of its preferences")
        case .bartender6, .ice: String(localized: "A copy of its preferences file")
        case .thaw: String(localized: "A profile export file")
        case .saneBar: String(localized: "The file SaneBar’s Export Settings wrote")
        }
    }
}

// MARK: - Previewing

private struct ProfileImportPreviewView: View {
    let preview: MenuBarAppImportPreview

    var body: some View {
        VStack(alignment: .leading, spacing: ThawSpacing.gutter) {
            VStack(alignment: .leading, spacing: ThawSpacing.tight) {
                Text("Import from \(preview.source.displayName)")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("\(preview.importedCount) settings come in; \(preview.notImportedCount) do not. Nothing has been added yet.")
                    .foregroundStyle(ThawInk.supporting)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: ThawSpacing.gutter) {
                    profilesSection
                    ForEach(preview.groups) { group in
                        ProfileImportGroupView(group: group)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 200, maxHeight: 420)
        }
    }

    private var profilesSection: some View {
        VStack(alignment: .leading, spacing: ThawSpacing.inset) {
            Text("Profiles to add")
                .font(ThawType.heading)
                .accessibilityAddTraits(.isHeader)
            if preview.profiles.isEmpty {
                Text("Nothing here can become a profile.")
                    .foregroundStyle(ThawInk.supporting)
            }
            ForEach(preview.profiles) { profile in
                profileRow(profile)
            }
        }
    }

    private func profileRow(_ profile: MenuBarAppImportPreview.ProfileRow) -> some View {
        VStack(alignment: .leading, spacing: ThawSpacing.hairline) {
            Text(verbatim: profile.name)
                .font(ThawType.body)
            Text(profileSummary(profile))
                .font(ThawType.caption)
                .foregroundStyle(ThawInk.supporting)
        }
        .accessibilityElement(children: .combine)
    }

    private func profileSummary(_ profile: MenuBarAppImportPreview.ProfileRow) -> String {
        var parts = [String]()
        if profile.itemCount > 0 {
            parts.append(String(localized: "\(profile.visibleCount) shown, \(profile.hiddenCount) hidden, \(profile.alwaysHiddenCount) always hidden"))
        } else {
            parts.append(String(localized: "Keeps your current layout"))
        }
        if profile.isSelectedInSource {
            parts.append(String(localized: "In use in \(preview.source.displayName)"))
        }
        if profile.followsDisplay {
            parts.append(String(localized: "Applies by itself on one display"))
        }
        if profile.followsDisplaySet {
            parts.append(String(localized: "Applies for an exact display combination"))
        }
        return parts.joined(separator: " · ")
    }
}

/// One area of the review, opened by a button (ButtonDisclosure). Each line is one static-text element, read as
/// "Imported: …" or "Not imported: …" with its note or reason as the value. Without the static-text trait SwiftUI made
/// each line an AXUnknown element and dropped its value, so VoiceOver and scripts didn't get the reasons (#256).
struct ProfileImportGroupView: View {
    let group: MenuBarAppImportPreview.Group
    @State private var isExpanded = false

    var body: some View {
        ButtonDisclosure(
            isExpanded: $isExpanded,
            hint: Text("Lists what comes in and what doesn't, with the reason for each")
        ) {
            Text("\(group.area.title): \(group.imported.count) come in, \(group.notImported.count) do not")
                .font(ThawType.label)
        } content: {
            VStack(alignment: .leading, spacing: ThawSpacing.tight) {
                ForEach(Array(group.imported.enumerated()), id: \.offset) { _, entry in
                    line(entry, symbol: "checkmark.circle")
                }
                ForEach(Array(group.notImported.enumerated()), id: \.offset) { _, entry in
                    line(entry, symbol: "minus.circle")
                }
            }
            .padding(.leading, ThawSpacing.gutter)
        }
    }

    private func line(_ entry: Bartender7ImportReport.Entry, symbol: String) -> some View {
        let subject = entry.title.displayName
        let detail = entry.outcome.detail.map { Text($0) }
        let imported = entry.outcome.isImported
        return HStack(alignment: .firstTextBaseline, spacing: ThawSpacing.tight) {
            Image(systemName: symbol)
                .foregroundStyle(imported ? Color.green : Color.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: ThawSpacing.hairline) {
                Text(verbatim: subject)
                if let detail {
                    detail
                        .font(ThawType.caption)
                        .foregroundStyle(ThawInk.supporting)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(imported ? Text("Imported: \(subject)") : Text("Not imported: \(subject)"))
        .accessibilityValue(detail ?? Text(verbatim: ""))
        .accessibilityAddTraits(.isStaticText)
    }
}
