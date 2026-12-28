//
//  ProfileSettingsPane.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import ThawUI
import UniformTypeIdentifiers

struct ProfileSettingsPane: View {
    @Environment(AppState.self) var appState
    @Environment(\.undoManager) private var undoManager
    let profileManager: ProfileManager

    /// Where the page asks for a file to export to or import from. Tests replace these so no panel opens.
    var fileChoosers = FileChoosers()
    /// Set in the settings process, where the app runs the page's actions.
    var remote: SettingsRemote? = .current

    @State private var newProfileName = ""
    @State private var isApplying = false
    @State private var editingProfileID: UUID?
    @State private var editingName = ""
    @State private var profileToDelete: UUID?
    @State var errorMessage: String?
    @State var importNotice: String?
    @State private var previewRevision = 0
    @State private var previewResponse: (request: PreviewRequest, value: ProfilePreview?)?
    @State private var selectedProfileID: UUID?
    /// The "Import from another menu bar app" sheet, while it is open.
    @State var appImport: ProfileImportModel?
    @FocusState private var isListFocused: Bool

    /// Applying or updating the same profile also invalidates an outstanding preview.
    struct PreviewRequest: Equatable {
        let profile: ProfileMetadata?
        let revision: Int
    }

    private var previewRequest: PreviewRequest {
        PreviewRequest(profile: selectedProfile, revision: previewRevision)
    }

    /// The profile whose details show under the list: the one picked, else
    /// the active one, else the first.
    private var selectedProfile: ProfileMetadata? {
        let profiles = profileManager.profiles
        return profiles.first { $0.id == selectedProfileID }
            ?? profiles.first { $0.id == profileManager.activeProfileID }
            ?? profiles.first
    }

    var body: some View {
        let request = previewRequest
        ThawForm {
            HeldLayoutElsewhereNotice()
            if let notice = profileManager.applyCoordinator.notice {
                ProfileApplyNoticeSection(
                    notice: notice,
                    isApplying: isApplying,
                    applyAgain: { applyProfile(id: notice.profileID) },
                    dismiss: { runner.dismissApplyNotice(notice.attemptID) }
                )
            }
            ThawSection {
                Text("Profiles")
            } content: {
                profileList
                createProfileControls
                if !profileManager.profiles.isEmpty {
                    StartupProfilePicker(profileManager: profileManager, errorMessage: $errorMessage, remote: remote)
                }
            } footer: {
                if !profileManager.profiles.isEmpty {
                    Text(AutomationSummary.profileSwitching(AutomationSummary.assignments(of: profileManager.profiles)))
                        .font(ThawType.footnote)
                        .foregroundStyle(ThawInk.supporting)
                }
            }

            if let selected = selectedProfile {
                ProfileSwitchesSection(
                    profileManager: profileManager,
                    displaySettings: appState.settings.displaySettings,
                    profile: selected,
                    errorMessage: $errorMessage,
                    remote: remote
                )
                ProfileLayoutBehaviorSection(
                    profileManager: profileManager,
                    profile: selected,
                    errorMessage: $errorMessage,
                    remote: remote
                )
                let received = previewResponse?.request == request
                ProfileChangesSection(
                    profile: received ? previewResponse?.value?.profile : nil,
                    diff: received ? previewResponse?.value?.diff : nil,
                    awaitsPreview: !received,
                    update: { updateProfile(id: selected.id, scope: $0) },
                    updateAll: updateConfigurationOnAllProfiles
                )
            }
            ProfileConfirmationSection()
            ProfileSyncSection(sync: appState.profileSync, remote: remote)
        }
        .task(id: request) {
            await previewProfile(request)
        }
        .sheet(item: $appImport) { model in
            ProfileImportSheet(model: model) { appImport = nil }
        }
        .errorAlert("Couldn’t complete the profile action", message: $errorMessage)
        .errorAlert("Profile import", message: $importNotice)
        .alert("Delete Profile?", item: $profileToDelete) { id in
            Button("Delete", role: .destructive) { runner.run(.delete(id: id)) }
            Button("Cancel", role: .cancel) { /* The alert dismisses itself; cancelling needs no other work. */ }
        } message: { id in
            if let profile = profileManager.profiles.first(where: { $0.id == id }) {
                Text("“\(profile.name)” will be deleted. If its saved content is available, you can undo this with Command-Z.")
            }
        }
    }

    // MARK: - Profile List

    @ViewBuilder
    private var profileList: some View {
        if profileManager.profiles.isEmpty {
            ThawEmptyState(
                systemImage: "rectangle.stack",
                title: "No profiles yet",
                caption: "Name your current setup below and choose Save Current to keep it as a profile."
            )
        } else {
            // One block of rows drawn like the sidebar's, so picking a
            // profile looks like picking a page, and the arrow keys step
            // through it once it has focus.
            VStack(spacing: ThawSpacing.hairline) {
                ForEach(profileManager.profiles) { profile in
                    profileRow(for: profile)
                        .contextMenu {
                            profileActions(for: profile)
                        }
                }
            }
            .thawKeyboardList(isFocused: $isListFocused) { direction in
                let ids = profileManager.profiles.map(\.id)
                if let next = ProfileListStep.profile(after: selectedProfile?.id, in: ids, moving: direction) {
                    selectedProfileID = next
                }
            }
            .listRowInsets(EdgeInsets(top: ThawSpacing.tight, leading: ThawSpacing.tight, bottom: ThawSpacing.tight, trailing: ThawSpacing.tight))
        }
    }

    /// The row's secondary actions, shared by its ⋯ menu and its context menu.
    @ViewBuilder
    private func profileActions(for profile: ProfileMetadata) -> some View {
        Button("Rename") {
            editingProfileID = profile.id
            editingName = profile.name
        }

        Button("Duplicate") { duplicateProfile(id: profile.id) }

        Button("Export…") { exportProfile(id: profile.id, name: profile.name) }

        // The notch's arrangement, saved into the profile now or left out (notch profiles, S11).
        if NotchModuleRegistry.offersSuite {
            Button { runner.run(.includeNotch(id: profile.id, included: profile.includesNotch != true)) } label: {
                profile.includesNotch == true ? Text("Leave Out the Notch Arrangement") : Text("Include the Notch Arrangement")
            }
        }

        Divider()

        Button("Delete", role: .destructive) {
            profileToDelete = profile.id
        }
    }

    private func profileRow(for profile: ProfileMetadata) -> some View {
        ProfileListRow(
            profile: profile,
            isSelected: profile.id == selectedProfile?.id,
            showsFocus: isListFocused,
            isActive: profile.id == profileManager.activeProfileID,
            isApplying: isApplying,
            isEditing: editingProfileID == profile.id,
            editingName: $editingName,
            select: { selectedProfileID = profile.id },
            apply: { applyProfile(id: profile.id) },
            commitRename: { commitRename(id: profile.id) },
            actions: { profileActions(for: profile) }
        )
    }

    // MARK: - Create Profile

    @ViewBuilder
    private var createProfileControls: some View {
        HStack(spacing: ThawSpacing.base) {
            TextField("New profile name", text: $newProfileName)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 250)
                .onSubmit(createProfile)

            Button("Save Current", action: createProfile)
                .buttonStyle(.settingsGlass)
                .disabled(newProfileName.trimmingCharacters(in: .whitespaces).isEmpty)
        }

        ProfileTransferButtons(
            hasProfiles: !profileManager.profiles.isEmpty,
            importProfiles: importProfile,
            importFromApp: openAppImport,
            addMacOSDefaults: { runner.run(.createMacOSDefaults) },
            exportProfiles: exportAllProfiles
        )
    }

    // MARK: - Actions

    var runner: ProfilePageRunner {
        ProfilePageRunner(
            performer: ProfilePagePerformer(profileManager: profileManager, appState: appState),
            remote: remote,
            undoManager: undoManager,
            errorMessage: $errorMessage
        )
    }

    private func createProfile() {
        let name = newProfileName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        runner.run(.create(name: name)) { outcome in
            if outcome != nil {
                newProfileName = ""
            }
        }
    }

    private func previewProfile(_ request: PreviewRequest) async {
        guard !Task.isCancelled, request == previewRequest else { return }
        previewResponse = nil
        guard let id = request.profile?.id else { return }
        do {
            let preview = try await runner.selectionPreview(id: id)
            guard !Task.isCancelled, request == previewRequest else { return }
            previewResponse = (request, preview)
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, request == previewRequest else { return }
            previewResponse = (request, nil)
            // The action that requested a refresh may already have a notice on screen.
            if errorMessage == nil { errorMessage = error.localizedDescription }
        }
    }

    private func applyProfile(id: UUID) {
        isApplying = true
        // What the apply would change says whether it restarts apps, which may need a yes first.
        runner.run(.preview(id: id)) { outcome in
            guard let preview = outcome?.preview else {
                isApplying = false
                return
            }
            runner.run(.apply(id: id, spacingRelaunchApproved: approvesSpacingRelaunch(for: preview))) { outcome in
                // The layout has run by now, so the Apply buttons stayed off until it ended.
                isApplying = false
                showResult(of: outcome)
            }
        }
    }

    /// After an action that changed a profile or the bar: shows the selected profile's changes
    /// again, and what the action has to say.
    private func showResult(of outcome: ProfilePageOutcome?) {
        guard let outcome else { return }
        previewRevision &+= 1
        if let notice = outcome.notice, outcome.applyNoticeID == nil {
            errorMessage = notice
        }
    }

    private func updateProfile(id: UUID, scope: ProfileManager.ProfileUpdateScope = .all) {
        runner.run(.update(id: id, scope: scope), then: showResult)
    }

    private func updateConfigurationOnAllProfiles() {
        runner.run(.updateSettingsInEveryProfile, then: showResult)
    }

    private func commitRename(id: UUID) {
        let name = editingName.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty {
            runner.run(.rename(id: id, name: name))
        }
        editingProfileID = nil
    }

    private func duplicateProfile(id: UUID) {
        let profile = profileManager.profiles.first { $0.id == id }
        let name = (profile?.name ?? String(localized: "Profile")) + " " + String(localized: "Copy")
        runner.run(.duplicate(id: id, name: name))
    }
}
