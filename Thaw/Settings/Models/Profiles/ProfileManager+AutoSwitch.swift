//
//  ProfileManager+AutoSwitch.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

extension ProfileManager {
    func profilesFeatureChanged() {
        if !ProfilesFeature.isOnInDefaults {
            StartupProfile.cancelPending(on: self)
            applyCoordinator.discardReadableRetries()
        }
        rebuildProfileHotkeys()
    }

    func reconcileDisplayEpisode(displayUUID: String?, connectedUUIDs: Set<String>? = nil) {
        guard let episode = applyCoordinator.episodes.condition(from: .display) else { return }
        let bound = profiles.contains { $0.id == episode.profileID && $0.associatedDisplayUUID == episode.condition }
        if !bound || connectedUUIDs?.contains(episode.condition) == false || displayUUID.map({ $0 != episode.condition }) == true {
            applyCoordinator.endCondition(.display)
        }
    }

    /// Applies the profile a settled display change resolved to. See DisplayProfileSwitch.
    func applyResolvedDisplayProfile(id: UUID) {
        guard let appState, let meta = profiles.first(where: { $0.id == id }) else { return }
        switchAutomatically(to: meta, on: appState, trigger: place().displayUUID ?? "settled display", source: .display, relaunchesApps: false)
    }

    /// Starts applying an automatic switch's profile, unless the launch gate keeps the live layout. The profile
    /// becomes active once its apply fully applies (PRF-019). The apply's layout task is in place on return, so a settle that ends meanwhile
    /// finds it pending instead of applying the profile again.
    /// A display-driven switch writes the profile's spacing without relaunching apps, so docking never restarts them.
    /// Every automatic path ends here, so this is where Profiles being off stops them.
    func switchAutomatically(
        to meta: ProfileMetadata, on appState: AppState, trigger: String, source: ProfileApplyEpisode.Source = .space, relaunchesApps: Bool = true
    ) {
        do {
            try trySwitchAutomatically(to: meta, on: appState, trigger: trigger, source: source, relaunchesApps: relaunchesApps)
        } catch {
            diagLog.error("Auto-switch for \(trigger) failed: \(error)")
        }
    }

    /// switchAutomatically, throwing when the profile can't be loaded, so a caller can fall back (a Focus end, PRF-007).
    func trySwitchAutomatically(
        to meta: ProfileMetadata, on appState: AppState, trigger: String, source: ProfileApplyEpisode.Source, relaunchesApps: Bool = true
    ) throws {
        guard ProfilesFeature.isOnInDefaults else { return }
        if source == .display || source == .space { StartupProfile.cancelPending(on: self) }
        let fallback = source == .startup && trigger == StartupProfile.condition
        let startup = fallback ? try StartupProfile.Snapshot(meta.id, from: self) : nil
        guard !keepsLiveLayoutAtLaunch(meta) else { return }
        let profile = try startup?.profile ?? loadProfile(id: meta.id)
        diagLog.info("Auto-switching to profile \(meta.name) for \(trigger)")
        let key = applyCoordinator.episodes.key(for: meta.id, source: source, condition: trigger)
        let options = ProfileApplication.Options(
            relaunchesApps: relaunchesApps, confirms: source != .startup, origin: .automatic(key), startup: startup
        )
        _ = ProfileApplication(manager: self, appState: appState).start(profile, options: options)
        #if DEBUG
            Self.automaticSwitchRecorder?(meta.id, relaunchesApps)
        #endif
    }

    /// Reapply after spacing relaunch resets positions, since auto-switch does not fire for the same active profile.
    /// applyOffset no-ops and layout waits for expected-set settling; the active profile remains unchanged.
    func reapplyActiveProfile(source: ProfileApplyEpisode.Source = .spacing) {
        guard ProfilesFeature.isOnInDefaults else { return }
        guard let appState else { return }
        guard let activeID = activeProfileID else { return }
        if let pending = layoutTask {
            guard pendingApplyProfileID != activeID else { return }
            Task { [weak self] in
                _ = await pending.value
                self?.reapplyActiveProfile(source: source)
            }
            return
        }
        do {
            let profile = try loadProfile(id: activeID)
            // A genuine spacing relaunch, or a settle, is a new event: its episode from last time mustn't suppress it (A-S1).
            if source == .spacing || source == .settle { applyCoordinator.endCondition(source) }
            let key = applyCoordinator.episodes.key(for: activeID, source: source, condition: source.rawValue)
            // A reapply keeps the apps it finds running (lead's ruling, PRF-019).
            applyProfile(profile, to: appState, previousProfileID: activeID, relaunchesApps: false, confirms: false, origin: .automatic(key))
        } catch {
            diagLog.error("reapplyActiveProfile failed: \(DiagnosticLogger.errorCode(error))")
        }
    }

    #if DEBUG
        /// Tests: told of each automatic switch started, with whether it may restart apps.
        @TaskLocal static var automaticSwitchRecorder: (@MainActor @Sendable (UUID, Bool) -> Void)?
        /// Tests: told of each reapply of the active profile (a spacing or settle apply) applyProfile starts, with the
        /// relaunchesApps it was given (N10).
        @TaskLocal static var reapplyRecorder: (@MainActor @Sendable (UUID, Bool) -> Void)?
    #endif
}
