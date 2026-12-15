//
//  ProfileManager+SpacingWave.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

extension ProfileManager {
    /// The spacing half of a profile apply: arms the item manager's settle, runs the wave, and tells the settle how it
    /// ended. Returns false when the apply was superseded, so its layout pass is skipped.
    ///
    /// The wave runs as an unstructured task, so it survives the superseding apply's cancellation of the layout task
    /// (see `sleepIgnoringCancellation(for:)`); the cancellation is checked again once it ends. A failed wave is treated
    /// as one that relaunched nothing.
    static func runSpacingWave(
        on itemManager: MenuBarItemManager,
        apply: @escaping @MainActor @Sendable () async throws -> MenuBarItemSpacingManager.ApplyOutcome,
        onError: @MainActor (any Error) -> Void
    ) async -> Bool {
        let concealedAtStart = itemManager.concealedLaunchBundleIDs()
        itemManager.barSettling.note(.spacingWaveStarted(cause: nil))
        let didRelaunch: Bool
        let recovered: Set<String>
        do {
            let outcome = try await Task { try await apply() }.value
            didRelaunch = outcome.didRelaunch
            recovered = outcome.recoveredBundleIDs
        } catch is CancellationError {
            // Drop preflight settling on cancellation so stale layout work cannot overwrite a newer apply.
            itemManager.barSettling.note(.spacingWaveEnded(cause: nil, outcome: .cancelled))
            return false
        } catch {
            onError(error)
            didRelaunch = false
            recovered = []
        }
        // The wave ignores this task's cancellation; recheck now and clean up rather than lay out a superseded profile.
        if Task.isCancelled {
            itemManager.barSettling.note(.spacingWaveEnded(cause: nil, outcome: .cancelled))
            return false
        }
        noteWaveEnded(didRelaunch: didRelaunch, recovered: recovered, concealedAtStart: concealedAtStart, on: itemManager)
        return true
    }

    /// Tells the item manager's settle how a profile's spacing wave ended. A wave that relaunched apps waits for them to
    /// reattach, except those Standard's assertion left out both when it started and when it ended, which can't re-pair
    /// (#231, F7). A no-op apply churned nothing, so its preflight is dropped and the following layout pass proceeds
    /// without waiting.
    static func noteWaveEnded(didRelaunch: Bool, recovered: Set<String>, concealedAtStart: Set<String>, on itemManager: MenuBarItemManager) {
        if didRelaunch {
            let expecting = BarSettling.Disturbance.expectedAfterWave(
                recovered: recovered, concealedAtStart: concealedAtStart, concealedAtEnd: itemManager.concealedLaunchBundleIDs()
            )
            itemManager.barSettling.note(.appsRelaunched(expecting: expecting, cause: nil))
        } else {
            itemManager.barSettling.note(.spacingWaveEnded(cause: nil, outcome: .noOp))
        }
    }
}
