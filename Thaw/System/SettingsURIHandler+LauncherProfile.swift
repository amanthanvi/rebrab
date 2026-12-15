//
//  SettingsURIHandler+LauncherProfile.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import ThawModuleKit

// MARK: - Launcher apply-profile (PRF-019)

extension SettingsURIHandler {
    /// A `profile-episode` counts only from Rebrab's own Triggers module, verified by its signature. Anyone else's is
    /// dropped, and the request applies as a manual one.
    static func trustedProfileEpisode(
        _ episode: UUID?, sender: SettingsURISender?, builtInTrust: (SettingsURISender?) -> Bool = { isBuiltInTrustedSender($0) }
    ) -> UUID? {
        guard let episode, let host = Bundle.main.bundleIdentifier,
              sender?.bundleIdentifier == host + ModuleLaunchEnvironment.moduleBundleSeparator + ModuleIdentifier.triggers.rawValue,
              builtInTrust(sender)
        else { return nil }
        return episode
    }

    static func applyProfileResponse(
        identifier: String,
        environment: LauncherEnvironment,
        requestId: String,
        episode: UUID?,
        retryCompleted: @escaping (ProfileApplyResult) -> Void
    ) async -> [String: Any] {
        if environment.isHostQuitting() {
            diagLog.info("Launcher URI: route=apply-profile outcome=refused-host-quitting")
            return LauncherURIResponse.failure(
                "host_quitting",
                details: "Rebrab is quitting",
                operation: .applyProfile,
                requestId: requestId
            )
        }
        let outcome: LauncherProfileApplyOutcome
        var result: ProfileApplyResult?
        if !environment.profilesOn() {
            outcome = .profilesOff
        } else if let profileID = UUID(uuidString: identifier), environment.profiles().contains(where: { $0.id == profileID }) {
            do {
                let origin = episode.map {
                    ProfileApplyOrigin.automatic(.init(profileID: profileID, source: .trigger, conditionGeneration: $0))
                } ?? .manual(.uri)
                let applied = try await ProfileApplication.$triggerRequestID.withValue(episode == nil ? nil : requestId) {
                    try await ProfileSwitchConfirmation.$externalRequest.withValue(true) {
                        try await environment.applyProfile(profileID, origin, episode == nil ? nil : retryCompleted)
                    }
                }
                result = applied
                outcome = LauncherProfileApplyOutcome(result: applied)
            } catch {
                diagLog.error("Launcher URI: route=apply-profile reason=load-failed error=\(DiagnosticLogger.errorCode(error))")
                outcome = .applyFailed
            }
        } else {
            outcome = .profileUnavailable
        }
        diagLog.info("Launcher URI: route=apply-profile outcome=\(outcome.rawValue)")
        return LauncherURIResponse.profileApplication(
            profileId: identifier,
            outcome: outcome,
            requestId: requestId,
            settingsApplied: result?.settings.wereApplied,
            notice: result?.notice,
            profileEpisode: episode,
            retryPending: result?.retryPending
        )
    }

    static func profileReply(_ result: ProfileApplyResult, requestId: String) -> [String: Any] {
        let episode: UUID?
        if case let .automatic(key) = result.origin { episode = key.conditionGeneration } else { episode = nil }
        return LauncherURIResponse.profileApplication(
            profileId: result.profileID.uuidString,
            outcome: LauncherProfileApplyOutcome(result: result),
            requestId: requestId,
            settingsApplied: result.settings.wereApplied,
            notice: result.notice,
            profileEpisode: episode,
            retryPending: result.retryPending
        )
    }
}
