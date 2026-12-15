//
//  ProfileManager+SpacingSeam.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension ProfileManager {
    typealias SpacingApply = @MainActor @Sendable () async throws -> MenuBarItemSpacingManager.ApplyOutcome

    /// An apply's spacing work for its wave: the spacing manager's offset. In DEBUG a test can stand in for it, to hold the
    /// wave and cancel the apply meanwhile (#336); Release has no seam.
    static func spacingApply(appState: AppState, relaunchApps: Bool) -> SpacingApply {
        #if DEBUG
            if let standIn = spacingApplyForTesting { return standIn }
        #endif
        return { try await appState.spacingManager.applyOffset(relaunchApps: relaunchApps) }
    }

    #if DEBUG
        /// Tests: the wave's work in place of the spacing manager's. The layout task inherits it.
        @TaskLocal static var spacingApplyForTesting: SpacingApply?
    #endif
}
