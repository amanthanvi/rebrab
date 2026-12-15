//
//  SettingsURIHandler+LauncherEnvironment.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

extension SettingsURIHandler {
    /// What the launcher operations read and do, narrowed so they run without an AppState.
    struct LauncherEnvironment {
        var hasAccessibilityPermission: () -> Bool
        var items: () -> [LauncherURIPayload.Item]
        var appearance: () -> SharedAppearance
        var profiles: () -> [ProfileMetadata]
        var activeProfileID: () -> UUID?
        /// Whether the Profiles module is on; off, no profile is applied.
        var profilesOn: () -> Bool
        var activateItem: (String) async -> MenuBarItemActivationOutcome
        /// Optional deputy-aware activation hook used by the live environment so `activate-item`
        /// carries the route's `DeputyAdmission` across async waits and into press commit checks (#399).
        var activateItemWithDeputy: ((String, DeputyAdmission?) async -> MenuBarItemActivationOutcome)?
        /// Applies a saved profile and returns the outcome of this request.
        var applyProfile: (UUID, ProfileApplyOrigin, ((ProfileApplyResult) -> Void)?) async throws -> ProfileApplyResult
        /// Moves items as a drop in the Layout pane would; see LayoutBatchMoveExecutor. The live one asks first when the
        /// move takes something out of a locked section, and runs it under that move's capability (MB-SEC-056).
        var moveItems: (LayoutBatchMove) async -> LayoutBatchMoveOutcome
        /// True while the host is draining for quit; refuses late `apply-profile` requests so they cannot race quit teardown.
        var isHostQuitting: () -> Bool = { false }
        /// Whether Zen Mode refuses to open this item now: it isn't on show (`MenuBarManager.zenRefusesOpen`, MB-REV-016b).
        var zenRefuses: (String) -> Bool = { _ in false }
        /// Says at the Mac that an open was refused for Zen Mode.
        var showZenRefusal: () -> Void = {}
        /// Whether a sender passes the signature check that lets its `profile-episode` count (trustedProfileEpisode).
        var trustsSender: (SettingsURISender?) -> Bool = { SettingsURIHandler.isBuiltInTrustedSender($0) }

        init(
            hasAccessibilityPermission: @escaping () -> Bool,
            items: @escaping () -> [LauncherURIPayload.Item],
            appearance: @escaping () -> SharedAppearance,
            profiles: @escaping () -> [ProfileMetadata],
            activeProfileID: @escaping () -> UUID?,
            profilesOn: @escaping () -> Bool,
            activateItem: @escaping (String) async -> MenuBarItemActivationOutcome,
            activateItemWithDeputy: ((String, DeputyAdmission?) async -> MenuBarItemActivationOutcome)? = nil,
            applyProfile: @escaping (UUID, ProfileApplyOrigin, ((ProfileApplyResult) -> Void)?) async throws -> ProfileApplyResult,
            moveItems: @escaping (LayoutBatchMove) async -> LayoutBatchMoveOutcome,
            isHostQuitting: @escaping () -> Bool = { false },
            zenRefuses: @escaping (String) -> Bool = { _ in false },
            showZenRefusal: @escaping () -> Void = {},
            trustsSender: @escaping (SettingsURISender?) -> Bool = { SettingsURIHandler.isBuiltInTrustedSender($0) }
        ) {
            self.hasAccessibilityPermission = hasAccessibilityPermission
            self.items = items
            self.appearance = appearance
            self.profiles = profiles
            self.activeProfileID = activeProfileID
            self.profilesOn = profilesOn
            self.activateItem = activateItem
            self.activateItemWithDeputy = activateItemWithDeputy
            self.applyProfile = applyProfile
            self.moveItems = moveItems
            self.isHostQuitting = isHostQuitting
            self.zenRefuses = zenRefuses
            self.showZenRefusal = showZenRefusal
            self.trustsSender = trustsSender
        }
    }
}
