//
//  ProfilePagePerformer.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

/// Runs the Profiles page's actions on the profiles and the menu bar, in the app.
@MainActor
struct ProfilePagePerformer {
    let profileManager: ProfileManager
    let appState: AppState

    /// What an action left, with what only the app can use: the step that undoes it and, for an
    /// apply, the wait for its layout.
    struct Done {
        var outcome = ProfilePageOutcome()
        var undo: ProfileUndoStep?
        /// Ends when the apply's layout has, with what to say when only its settings went through.
        var applying: Task<ProfilePageOutcome, Never>?

        init(outcome: ProfilePageOutcome = ProfilePageOutcome()) {
            self.outcome = outcome
        }

        init(undo: ProfileUndoStep, named name: String) {
            outcome.undoName = name
            self.undo = undo
        }
    }

    func perform(_ action: ProfilePageAction) throws -> Done {
        switch action {
        case .create, .createMacOSDefaults:
            return try create(action)
        case let .preview(id):
            let profile = try profileManager.loadProfile(id: id)
            return Done(outcome: ProfilePageOutcome(preview: ProfilePreview(profile: profile, diff: try diff(for: profile))))
        case let .apply(id, spacingRelaunchApproved):
            return try apply(id: id, spacingRelaunchApproved: spacingRelaunchApproved)
        case let .update(id, scope):
            return try update(id: id, scope: scope)
        case .updateSettingsInEveryProfile:
            return updateSettingsInEveryProfile()
        case .rename, .includeNotch, .duplicate, .delete:
            return try performOnOneProfile(action)
        case .currentSetup:
            let content = try profileManager.capturedContent(from: appState)
            return Done(outcome: ProfilePageOutcome(currentSetup: Profile(name: "Current", content: content)))
        case .export, .importFile, .edit:
            return try Done(outcome: performWithoutUndo(action))
        }
    }

    /// The actions the page has no undo for: files and what switches to a profile.
    private func performWithoutUndo(_ action: ProfilePageAction) throws -> ProfilePageOutcome {
        switch action {
        case let .export(id):
            return try export(id: id)
        case let .importFile(contents):
            return try ProfilePageOutcome(imported: profileManager.importProfile(fromContents: contents))
        case let .edit(edit):
            try edit.apply(to: profileManager)
        default:
            break
        }
        return ProfilePageOutcome()
    }

    /// What applying the profile would change on the bar and in the settings as they are now. Throws when the bar can't be read.
    func diff(for profile: Profile) throws -> ProfileLayoutDiff {
        var diff = try ProfileLayoutDiff.between(
            current: profileManager.currentLayoutSnapshot(from: appState),
            profile: profile.menuBarLayout
        )
        diff.settingChanges = ProfilePreviewChanges.settingChanges(of: profile, appState: appState)

        // Warn only if the spacing the apply leaves on the menu bar's display would relaunch apps.
        let offset = ProfileRelaunchSafety.spacingOffset(of: profile, activeDisplayUUID: appState.settings.displaySettings.activeMenuBarDisplayUUID)
        // The mode in effect once the profile is applied, merged the way the apply merges it.
        let applyMode = ProfileRelaunchSafety.merged(profile, onto: appState.settings.displaySettings).applyMode
        if applyMode == .relaunchApps, !appState.spacingManager.isOnDisk(offset: offset) {
            diff.relaunchingSpacingOffset = offset
        }
        return diff
    }

    private func create(_ action: ProfilePageAction) throws -> Done {
        guard case let .create(name) = action else {
            // The macOS Defaults preset is saved, not applied, so the active profile stays.
            let id = try profileManager.saveMacOSDefaultsProfile(from: appState)
            return Done(undo: .delete(id: id), named: String(localized: "Add macOS Defaults Profile"))
        }
        let id = try profileManager.saveProfile(name: name, from: appState)
        profileManager.selectWithoutApplying(id, origin: .create)
        return Done(undo: .delete(id: id), named: String(localized: "Create Profile"))
    }

    private func apply(id: UUID, spacingRelaunchApproved: Bool) throws -> Done {
        let task = try profileManager.switchToProfile(
            id: id, on: appState, spacingRelaunchApproved: spacingRelaunchApproved, confirms: false, origin: .manual(.profilesPage)
        )
        var done = Done()
        done.applying = Task {
            let result = await task.value
            return ProfilePageOutcome(notice: result.notice, applyNoticeID: result.attemptID)
        }
        return done
    }

    private func update(id: UUID, scope: ProfileManager.ProfileUpdateScope) throws -> Done {
        try ProfileLayoutHold.refuseUpdate(scope, appState: appState)
        let previous = try profileManager.loadProfile(id: id)
        try profileManager.updateProfile(id: id, scope: scope, appState: appState)
        let name = switch scope {
        case .all: String(localized: "Save Profile")
        case .layoutOnly: String(localized: "Save Layout")
        case .configurationOnly: String(localized: "Save Configuration")
        }
        return Done(undo: .replace([previous]), named: name)
    }

    private func updateSettingsInEveryProfile() -> Done {
        var failed = 0
        var previous: [Profile] = []
        for profile in profileManager.profiles {
            do {
                try previous.append(profileManager.loadProfile(id: profile.id))
                try profileManager.updateProfile(id: profile.id, scope: .configurationOnly, appState: appState)
            } catch {
                failed += 1
            }
        }
        var done = previous.isEmpty ? Done() : Done(undo: .replace(previous), named: String(localized: "Save Configuration on All Profiles"))
        if failed > 0 {
            done.outcome.notice = String(localized: "Failed to update configuration on \(failed) profiles.")
        }
        return done
    }

    /// The actions on one profile in the list, each with its undo.
    private func performOnOneProfile(_ action: ProfilePageAction) throws -> Done {
        switch action {
        case let .rename(id, name): try rename(id: id, to: name)
        case let .includeNotch(id, included): try includeNotch(id: id, included: included)
        case let .duplicate(id, name): try duplicate(id: id, name: name)
        case let .delete(id): try delete(id: id)
        default: Done()
        }
    }

    private func includeNotch(id: UUID, included: Bool) throws -> Done {
        let previous = try profileManager.loadProfile(id: id)
        try profileManager.setNotchIncluded(included, profileID: id, appState: appState)
        return Done(
            undo: .replace([previous]),
            named: included ? String(localized: "Include the Notch Arrangement") : String(localized: "Leave Out the Notch Arrangement")
        )
    }

    private func rename(id: UUID, to name: String) throws -> Done {
        let previousName = profileManager.profiles.first { $0.id == id }?.name
        try profileManager.renameProfile(id: id, to: name)
        guard let previousName, previousName != name else { return Done() }
        return Done(undo: .rename(id: id, to: previousName), named: String(localized: "Rename Profile"))
    }

    private func duplicate(id: UUID, name: String) throws -> Done {
        let existingIDs = Set(profileManager.profiles.map(\.id))
        try profileManager.duplicateProfile(id: id, newName: name)
        guard let created = profileManager.profiles.first(where: { !existingIDs.contains($0.id) }) else { return Done() }
        return Done(undo: .delete(id: created.id), named: String(localized: "Duplicate Profile"))
    }

    private func delete(id: UUID) throws -> Done {
        let (profile, shortcut) = (try ProfileDeletion.snapshotForUndo { try profileManager.loadProfile(id: id) }, ProfileApplyShortcuts().shortcut(for: id))
        let index = profileManager.profiles.firstIndex { $0.id == id }
        let metadata = index.map { profileManager.profiles[$0] }
        let wasActive = profileManager.activeProfileID == id
        try profileManager.deleteProfile(id: id)
        if wasActive {
            profileManager.selectWithoutApplying(nil, origin: .delete(deletedID: id))
            appState.itemManager.clearActiveProfileLayout()
        }
        guard let profile, let index, let metadata else { return Done() }
        return Done(
            undo: .restore(profile: profile, metadata: metadata, at: index, wasActive: wasActive, shortcut: shortcut, choiceRevision: profileManager.launchGate.choiceRevision),
            named: String(localized: "Delete Profile")
        )
    }

    private func export(id: UUID?) throws -> ProfilePageOutcome {
        guard let id else {
            let (json, unreadable) = profileManager.exportAllProfiles()
            guard let json else {
                throw ProfilePageFailure(message: String(localized: "Failed to encode profiles for export."))
            }
            let notice = unreadable.isEmpty
                ? nil
                : String(localized: "Exported, except profiles that couldn't be read: \(unreadable.formatted(.list(type: .and)))")
            return ProfilePageOutcome(exported: Data(json.utf8), notice: notice)
        }
        return try throughTemporaryFile { file in
            try profileManager.exportProfile(id: id, to: file)
            return try ProfilePageOutcome(exported: Data(contentsOf: file))
        }
    }

    /// The profile store exports to a file, while the page deals in the file's contents: a file the
    /// person chose may only be open to the process that asked them.
    private func throughTemporaryFile<Value>(_ body: (URL) throws -> Value) throws -> Value {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        return try body(file)
    }
}
