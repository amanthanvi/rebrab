//
//  OtherAppsSection.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import ThawUI
import UniformTypeIdentifiers

/// The apps allowed to change settings with rebrab:// links. It sits on
/// Privacy because each entry is a grant, like a permission. The list is kept
/// in preferences any program running as the user can write, so each row says
/// how its approval is pinned and marks a row that names another app (#159).
struct OtherAppsSection: View {
    @Bindable var settings: PrivacySettings
    @State private var isChoosingApp = false
    private var approvals: PrivacyApprovalsCoordinator { settings.approvalEdits }

    var body: some View {
        ThawSection("Apps that change settings") {
            switchRow

            ForEach(settings.whitelistedApps) { app in
                allowedAppRow(app)
            }

            Text("A program running as you can add itself to this list without asking. Each row shows how its app is identified: remove any you didn’t approve, and leave this off unless you use it.")
                .font(ThawType.caption)
                .foregroundStyle(ThawInk.supporting)

            Text("Removing an app also ends the reveal holds and Spaces requests made under that approval.")
                .font(ThawType.caption)
                .foregroundStyle(ThawInk.supporting)

            if settings.hasSwitchProjection, settings.isSettingsURIEnabled {
                HStack(spacing: ThawSpacing.base) {
                    Button("Choose App…") { isChoosingApp = true }
                        .buttonStyle(.settingsGlass)

                    #if DEBUG
                        Button("Add \(Constants.displayName) (Test)") {
                            settings.addCurrentApp()
                        }
                        .buttonStyle(.settingsGlass)
                    #endif
                }
                .disabled(!approvals.canEdit)
            }

            endAccessRow

            if approvals.phase != .idle {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(Text(Self.progressLabel(for: approvals.pendingEdit)))
            }

            if let banner = approvals.banner {
                Text(Self.bannerText(banner))
                    .foregroundStyle(ThawInk.supporting)
            }

            ForEach(approvals.unconfirmed) { edit in
                unconfirmedRow(edit)
            }

            if approvals.unconfirmed.contains(where: { Self.needsOffOrQuit($0, settings: settings) }) {
                Text("Turn off ‘Let apps change settings’ or quit the approved app to release its remaining holds and Spaces requests.")
                    .foregroundStyle(ThawInk.supporting)
            }

            if let error = approvals.errorMessage, !approvals.unavailable {
                Text(error)
                    .font(ThawType.caption)
                    .foregroundStyle(Color.warning)
            }

            if approvals.unavailable {
                Text("Reopen Settings to reconnect to the app.")
                    .foregroundStyle(ThawInk.supporting)
            } else if settings.isDetached || approvals.hasAnyUnconfirmed {
                Button("Refresh Approved Apps") { approvals.refresh() }
                    .buttonStyle(.settingsGlass)
                    .disabled(!approvals.canRefresh)
            }
        }
        .settingsSearchAnchor("privacy.otherApps")
        .onAppear { approvals.paneDidAppear() }
        .onDisappear { approvals.paneDidDisappear() }
        .fileImporter(isPresented: $isChoosingApp, allowedContentTypes: [.application]) { result in
            addChosenApp(result)
        }
    }

    /// The switch shows only what the app reported: none before its first answer (#414).
    @ViewBuilder private var switchRow: some View {
        let label = ThawRowLabel(
            "Let apps change settings",
            detail: "Apps you approve can change \(Constants.displayName)’s settings, show hidden items and arrange the menu bar with rebrab:// links. Pressing or reading other apps’ menu bar items asks you separately. Turning off ‘Let apps change settings’ ends the grants you gave through Menu Bar Access and the reveal holds and Spaces requests made through app approvals. Shortcuts can ask again."
        )
        if settings.hasSwitchProjection {
            Toggle(isOn: Self.switchBinding(settings)) { label }
                .disabled(!approvals.canEdit)
        } else {
            HStack {
                label
                Spacer()
                if !approvals.unavailable {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Reading app approvals")
                }
            }
        }
    }

    private var endAccessRow: some View {
        HStack(spacing: ThawSpacing.row) {
            ThawRowLabel(
                "End Menu Bar Access Now",
                detail: "Ends the grants you gave to apps and Shortcuts to read or press menu bar items. They can ask again."
            )
            Spacer()
            Button("End Menu Bar Access Now") { approvals.end() }
                .buttonStyle(.settingsGlass)
                .disabled(!approvals.canEnd)
        }
        .settingsSearchAnchor("privacy.menuBarAccess")
    }

    @ViewBuilder
    private func unconfirmedRow(_ edit: PrivacyApprovalsCoordinator.Unconfirmed) -> some View {
        switch edit.target {
        case .row:
            Text("Couldn’t confirm the change for \(SenderText.identifier(edit.bundleID)).")
                .foregroundStyle(Color.warning)
            if Self.offersRemoveAgain(edit, settings: settings) {
                Button("Remove again") { settings.removeFromWhitelist(bundleId: edit.bundleID) }
                    .buttonStyle(.settingsGlass)
                    .disabled(!approvals.canEdit)
            }
        case .switchControl:
            Text("Couldn’t confirm the change to ‘Let apps change settings’.")
                .foregroundStyle(Color.warning)
            let on = edit.switchOn ?? false
            Button(on ? "Turn On Again" : "Turn Off Again") { settings.setSwitch(on) }
                .buttonStyle(.settingsGlass)
                .disabled(!approvals.canEdit)
        case .endAccess:
            Text("Couldn’t confirm that the grants you gave through Menu Bar Access ended.")
                .foregroundStyle(Color.warning)
            Button("End Menu Bar Access Again") { approvals.end() }
                .buttonStyle(.settingsGlass)
                .disabled(!approvals.canEnd)
        }
    }

    static func bannerText(_ banner: PrivacyApprovalsCoordinator.Banner) -> LocalizedStringResource {
        switch banner {
        case .switchedOff: "‘Let apps change settings’ was turned off. The grants you gave through Menu Bar Access ended. Reveal holds and Spaces requests made through app approvals ended."
        case .accessEnded: "The grants you gave through Menu Bar Access ended."
        case .unlistedAccessEnded: "This app is no longer listed. Rebrab ended the access it still had."
        }
    }

    static func progressLabel(for edit: ApprovalsSettingsLink.Edit?) -> LocalizedStringResource {
        switch edit {
        case .setSwitch(on: false): "Turning off ‘Let apps change settings’…"
        case .setSwitch(on: true): "Turning on ‘Let apps change settings’…"
        case .endAccess: "Ending Menu Bar Access…"
        case .add, .remove, nil: "Updating approved apps"
        }
    }

    private func allowedAppRow(_ app: PrivacySettings.WhitelistedApp) -> some View {
        HStack(spacing: ThawSpacing.row) {
            Group {
                if let icon = app.icon {
                    Image(nsImage: icon)
                        .resizable()
                        .scaledToFit()
                } else {
                    Image(systemName: "app")
                        .foregroundStyle(ThawInk.supporting)
                }
            }
            .frame(width: 20, height: 20)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(app.displayName)
                    .help(app.bundleId)

                ForEach(PrivacySettings.notes(for: app), id: \.self) { note in
                    Text(note.text)
                        .font(.caption)
                        .foregroundStyle(note.isWarning ? Color.warning : ThawInk.supporting)
                }
            }

            Spacer()

            Button("Remove") {
                settings.removeFromWhitelist(bundleId: app.bundleId)
            }
            .buttonStyle(.plain)
            .foregroundStyle(ThawInk.supporting)
            .accessibilityLabel("Remove \(app.displayName)")
            .disabled(!approvals.canEdit)
        }
    }

    private func addChosenApp(_ result: Result<URL, Error>) {
        guard approvals.canEdit else { return }
        let url: URL
        switch result {
        case let .success(selected):
            url = selected
        case let .failure(error):
            if (error as NSError).code != NSUserCancelledError {
                approvals.showError(String(localized: "The app could not be selected. Try again."))
            }
            return
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        let choice = PrivacySettings.choice(forBundleID: Bundle(url: url)?.bundleIdentifier, allowed: settings.whitelistedApps.map(\.bundleId))
        switch choice {
        case let .add(bundleID):
            settings.addToWhitelist(appAt: url, bundleID: bundleID)
        case .alreadyAllowed:
            approvals.showError(ApprovalsSettingsLink.EditError.alreadyAllowed.localizedDescription)
        case .noBundleID:
            approvals.showError(String(localized: "Choose an application with a bundle identifier."))
        }
    }
}

extension OtherAppsSection {
    /// The switch row's binding: it shows the app's projection and asks the app to change it, never writing the stored
    /// switch or the model itself (#414).
    static func switchBinding(_ settings: PrivacySettings) -> Binding<Bool> {
        Binding(get: { settings.isSettingsURIEnabled }, set: { settings.setSwitch($0) })
    }
}
