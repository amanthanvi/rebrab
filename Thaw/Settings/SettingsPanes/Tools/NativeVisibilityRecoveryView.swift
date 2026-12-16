//
//  NativeVisibilityRecoveryView.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import SwiftUI
import ThawUI

struct NativeVisibilityRecoveryView: View {
    @State private var model: NativeVisibilityRecoveryModel
    @State private var confirmsRestore = false
    @State private var confirmsSetAside = false
    @State private var confirmsBypass = false

    /// Tests pass a model over their own records; the app reads the live ones.
    init(model: NativeVisibilityRecoveryModel = .live()) {
        _model = State(initialValue: model)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ThawSpacing.gutter) {
            Text("Restore missing menu bar items")
                .settingsSearchAnchor("tools.restoreMissingMenuBarItems")
                .font(ThawType.heading)
            Text("Normal hiding is stopped in this window. Recovery changes app visibility only, not your saved layout or positions.")
                .foregroundStyle(ThawInk.supporting)

            ScrollView {
                VStack(alignment: .leading, spacing: ThawSpacing.inset) {
                    if model.isBusy {
                        ProgressView("Checking menu bar visibility…")
                    } else {
                        if let message = model.successMessage {
                            Text(message)
                        }
                        if !model.skipped.isEmpty {
                            skippedList
                        }
                        if !model.setAsideLocations.isEmpty {
                            setAsideNotice
                        }
                        if model.recordIsUnreadable {
                            unreadableRecord
                        } else if model.hasLoaded {
                            inventory
                        }
                    }

                    if let error = model.errorMessage {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                        Text("Recovery records are kept until the visibility settings are verified. You can also enable the affected apps in System Settings.")
                            .foregroundStyle(ThawInk.supporting)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Link("Open Menu Bar Settings", destination: URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension")!)
                Spacer()
                Button("Quit Recovery") { NSApp.terminate(nil) }
                    .buttonStyle(.settingsGlass)
                    .disabled(model.isBusy)
                    .keyboardShortcut(.cancelAction)
                if model.supportsRecoveryBypass {
                    Button("Skip Recovery…") { confirmsBypass = true }
                        .buttonStyle(.settingsGlass)
                        .disabled(model.isBusy)
                }
                Button("Check Again") { Task { await model.load() } }
                    .buttonStyle(.settingsGlass)
                    .disabled(model.isBusy)
                Button("Restore Visibility…") { confirmsRestore = true }
                    .buttonStyle(.thawProminent)
                    .disabled(!model.canRestore)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(ThawSpacing.gutter)
        .frame(minWidth: 620, minHeight: 480)
        .task { await model.load() }
        .confirmationDialog("Switch the selected apps back on?", isPresented: $confirmsRestore, titleVisibility: .visible) {
            Button("Restore Visibility") { Task { await model.restore() } }
            Button("Cancel", role: .cancel) { /* The dialog dismisses itself; cancelling needs no other work. */ }
        } message: {
            Text("The selected apps \(Constants.displayName) switched off are switched back on; no app is switched off. A copy of Control Center’s app list is saved first when it can be; if it can’t, the apps are still switched on, and you’re told. Your saved layout and positions will not be changed. Per-app hiding stays off.")
        }
        .alert("Skip recovery?", isPresented: $confirmsBypass) {
            Button("Skip Recovery") { model.bypassRecovery() }
            Button("Cancel", role: .cancel) {
                // Keep recovery active unless the user confirms.
            }
        } message: {
            Text("\(Constants.displayName) will keep the recovery records as backups and continue with Native hiding off. Some apps may remain hidden. Your saved layout and positions will not be changed.")
        }
        .alert("Set aside the unreadable record?", isPresented: $confirmsSetAside) {
            Button("Set Aside") { model.setAsideUnreadableRecords() }
            Button("Cancel", role: .cancel) {
                // Closing the alert is all Cancel does; the record stays where it is.
            }
        } message: {
            Text("\(Constants.displayName) keeps the file under a new name. Afterwards it can't tell which apps it switched off, so it switches none back on: turn them on in System Settings → Menu Bar.")
        }
    }

    /// The apps Rebrab switched off, each to select, and the others, for System Settings.
    @ViewBuilder
    private var inventory: some View {
        if model.recorded.isEmpty {
            Text("\(Constants.displayName) didn’t switch off any app that is still off.")
                .foregroundStyle(ThawInk.supporting)
        } else {
            Text("Switched off by \(Constants.displayName)")
                .font(ThawType.heading)
            Text("Restore Visibility switches the selected apps back on.")
                .foregroundStyle(ThawInk.supporting)
            ForEach(model.recorded) { entry in
                Toggle(isOn: Binding(
                    get: { model.selectedBundleIDs.contains(entry.id) },
                    set: { isOn in
                        if isOn { model.selectedBundleIDs.insert(entry.id) } else { model.selectedBundleIDs.remove(entry.id) }
                    }
                )) {
                    VStack(alignment: .leading) {
                        Text(verbatim: entry.name)
                        Text(Self.detail(entry))
                            .font(ThawType.caption)
                            .foregroundStyle(ThawInk.supporting)
                    }
                }
                .toggleStyle(.thawCheckbox)
                .disabled(model.isBusy)
            }
        }
        if !model.readsSystemList {
            Text("Apps switched off in System Settings aren’t listed: \(Constants.displayName) reads Control Center’s app list only after you give it access, which Per-app hiding asks for. Check System Settings → Menu Bar.")
                .foregroundStyle(ThawInk.supporting)
        } else if !model.candidates.isEmpty {
            Text("Switched off in System Settings")
                .font(ThawType.heading)
            // Only what Rebrab switched off is Rebrab's to switch on.
            Text("\(Constants.displayName) didn’t switch these off, so it leaves them as they are. Turn them on in System Settings → Menu Bar if you want them back.")
                .foregroundStyle(ThawInk.supporting)
            ForEach(model.candidates) { candidate in
                VStack(alignment: .leading) {
                    Text(verbatim: candidate.name)
                    Text(verbatim: candidate.id)
                        .font(ThawType.caption)
                        .foregroundStyle(ThawInk.supporting)
                }
            }
        }
    }

    /// The selected apps the last restore left as they were.
    @ViewBuilder
    private var skippedList: some View {
        Text("Not switched back on")
            .font(ThawType.heading)
        ForEach(model.skipped) { skipped in
            VStack(alignment: .leading) {
                Text(verbatim: skipped.name)
                Text(verbatim: "\(skipped.id): \(skipped.reason)")
                    .font(ThawType.caption)
                    .foregroundStyle(ThawInk.supporting)
                    .textSelection(.enabled)
            }
        }
    }

    /// Why there is no app list yet, and the one way forward.
    @ViewBuilder
    private var unreadableRecord: some View {
        Text("\(Constants.displayName) can't read its record of the apps it hid")
            .font(ThawType.heading)
        Text("The file that lists which apps \(Constants.displayName) switched off in System Settings → Menu Bar is damaged or was written by a version this one can't read. Until it is set aside, \(Constants.displayName) can't show which apps it hid.")
            .foregroundStyle(ThawInk.supporting)
        Button("Set Aside Record…") { confirmsSetAside = true }
            .buttonStyle(.settingsGlass)
            .disabled(model.isBusy)
    }

    private var setAsideNotice: some View {
        VStack(alignment: .leading, spacing: ThawSpacing.tight) {
            Text("The previous recovery records are kept at:")
            Text(verbatim: model.setAsideLocations.map(\.path).joined(separator: "\n"))
                .font(ThawType.detail)
                .textSelection(.enabled)
        }
    }

    /// The bundle identifier, and when Rebrab switched the app off.
    static func detail(_ entry: NativeVisibilityRecoveryModel.Entry) -> String {
        let name = AppleMenuItems.recoverySwitch(entry.id).map(AppleMenuItems.name) ?? entry.id
        guard let date = entry.switchedOffAt else { return name }
        let when = date.formatted(date: .abbreviated, time: .shortened)
        return String(localized: "\(name), switched off \(when)")
    }
}

#if DEBUG
    /// Sample records stand in for the real ones. Quit Recovery still ends the preview process.
    #Preview("Recovery with apps to restore") {
        NativeVisibilityRecoveryView(model: .preview())
    }

    #Preview("Recovery with unreadable record") {
        NativeVisibilityRecoveryView(model: .preview(unreadableRecord: true))
    }
#endif
