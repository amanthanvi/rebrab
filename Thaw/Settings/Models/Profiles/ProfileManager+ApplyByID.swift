//
//  ProfileManager+ApplyByID.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation

extension ProfileManager {
    /// Returns the loaded profile and the result of this apply, even if another apply has started.
    @discardableResult
    func applyProfileAwaitingLayout(
        id: UUID,
        to appState: AppState,
        spacingRelaunchApproved: Bool = false,
        origin: ProfileApplyOrigin = .manual(.menu),
        onReadableRetryCompletion: ((ProfileApplyResult) -> Void)? = nil
    ) async throws -> (profile: Profile, result: ProfileApplyResult) {
        let profile = try loadProfile(id: id)
        let task = ProfileApplication(manager: self, appState: appState).start(profile, options: .init(
            spacingRelaunchApproved: spacingRelaunchApproved,
            origin: origin,
            onReadableRetryCompletion: onReadableRetryCompletion
        ))
        return await (profile, task.value)
    }

    /// The reply may be delivered after the request's task has returned and another apply has taken ownership.
    func currentTriggerReply(_ reply: ProfileApplyResult) -> ProfileApplyResult {
        guard case let .automatic(key) = reply.origin, key.source == .trigger, reply.settings.wereApplied,
              applyCoordinator.settingsOwnership?.attemptID != reply.attemptID
        else { return reply }
        return ProfileApplyRequest(attemptID: reply.attemptID, profileID: reply.profileID, origin: reply.origin)
            .result(settings: reply.settings, layout: .superseded, backupURL: reply.backupURL)
    }

    /// Runs a Shortcuts action or URL request with the standard named confirmation, and returns this apply's result.
    func applyExternalProfileAwaitingLayout(
        id: UUID,
        to appState: AppState,
        origin: ProfileApplyOrigin,
        onReadableRetryCompletion: ((ProfileApplyResult) -> Void)? = nil
    ) async throws -> (profile: Profile, result: ProfileApplyResult) {
        try await ProfileSwitchConfirmation.$externalRequest.withValue(true) {
            try await applyProfileAwaitingLayout(
                id: id,
                to: appState,
                origin: origin,
                onReadableRetryCompletion: onReadableRetryCompletion
            )
        }
    }

    @discardableResult
    func switchToProfile(
        id: UUID,
        on appState: AppState,
        relaunchesApps: Bool = true,
        spacingRelaunchApproved: Bool = false,
        confirms: Bool = true,
        origin: ProfileApplyOrigin = .manual(.menu)
    ) throws -> Task<ProfileApplyResult, Never> {
        applyProfile(
            try loadProfile(id: id),
            to: appState,
            relaunchesApps: relaunchesApps,
            spacingRelaunchApproved: spacingRelaunchApproved,
            confirms: confirms,
            origin: origin
        )
    }

    @discardableResult
    func applyProfile(
        _ profile: Profile,
        to appState: AppState,
        previousProfileID: UUID? = nil,
        relaunchesApps: Bool = true,
        spacingRelaunchApproved: Bool = false,
        confirms: Bool = true,
        origin: ProfileApplyOrigin = .manual(.menu)
    ) -> Task<ProfileApplyResult, Never> {
        #if DEBUG
            if case let .automatic(key) = origin, key.source == .spacing || key.source == .settle {
                Self.reapplyRecorder?(profile.id, relaunchesApps)
            }
        #endif
        return ProfileApplication(manager: self, appState: appState).start(profile, options: .init(
            previousProfileID: previousProfileID,
            relaunchesApps: relaunchesApps,
            spacingRelaunchApproved: spacingRelaunchApproved,
            confirms: confirms,
            origin: origin
        ))
    }
}
