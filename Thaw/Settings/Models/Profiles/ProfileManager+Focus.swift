//
//  ProfileManager+Focus.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// A Focus filter's profile (PRF-007, PRF-015): applied when a Focus starts, and when it ends the profile from before it
/// comes back, unless you switched meanwhile or the Space or display changed (FocusProfileSession.decide).
extension ProfileManager {
    /// The profile in force: the active one, or, before a launch's first switch, the one active at quit.
    var profileInPlace: UUID? {
        activeProfileID ?? launchGate.record?.lastActiveProfileID
    }

    /// Restores the Focus comparison when a mixed apply left no fully active profile at quit.
    var profileSettingsOwner: UUID? {
        (applyCoordinator.settingsOwnership ?? launchGate.record?.settingsOwnership)?.attemptID
    }

    /// A spacing or settle reapply of the same Focus profile keeps the Focus session's ownership.
    func settingsOwnership(for request: ProfileApplyRequest) -> ProfileSettingsOwnership {
        if request.origin.isMaintenance,
           let session = focusSessions.session, session.applied == request.profileID,
           let owner = session.settingsOwner, owner == profileSettingsOwner
        {
            return .init(profileID: request.profileID, attemptID: owner)
        }
        return .init(profileID: request.profileID, attemptID: request.attemptID)
    }

    /// The Space or display choice where the bar is now; nil (unknown) while the Space's key isn't published.
    func focusChoice(_ place: (spaceKey: String?, displayUUID: String?)) -> AutomaticProfileChoice? {
        guard let spaceKey = place.spaceKey else { return nil }
        if profile(forSpaceKey: spaceKey) == nil, profiles.contains(where: { $0.associatedDisplaySet != nil }) {
            guard let connected = connectedDisplaySet()?.identifiers, let display = place.displayUUID, connected.contains(display) else { return nil }
            if profiles.contains(where: { $0.associatedDisplaySet?.identifiers == connected }) {
                return .displaySet(identifiers: connected)
            }
        }
        return AutomaticProfileChoice.choose(spaceKey: spaceKey, spaceHasProfile: { profile(forSpaceKey: $0) != nil }, displayUUID: place.displayUUID)
    }

    /// A newer Focus can arrive while reading the filter or announcing it to modules.
    private var acceptsStartupFocus: Bool {
        !Task.isCancelled && !focusFilterActive && !applyCoordinator.episodes.hasCondition(from: .focus)
    }

    /// At launch: the active Focus filter's profile, else what a Focus that ended while Rebrab was quit leaves, else the
    /// Space's or display's, then the optional startup profile. A failed read keeps the session and skips the fallback.
    func applyStartupProfile() async {
        guard launchGate.begin() else { return }
        defer { launchGate.close() }
        // A manifest failure cannot tell whether the saved session's profiles still exist.
        guard manifestLoadError == nil else { return }
        guard ProfilesFeature.isOnInDefaults else {
            focusSessions.clear()
            await applyProfileForSpaceOrDisplay()
            return
        }
        let startupID = StartupProfile.selected(in: profiles)?.id
        let revision = launchGate.choiceRevision
        let requested: String?
        do {
            requested = try await focusFilterSignal.readActiveProfileID()
        } catch {
            guard acceptsStartupFocus else { return }
            diagLog.debug("Couldn't read the Focus filter on startup: \(error)")
            // Always apply spacing to correct offsets left by another display's session; matching offsets no-op.
            await applyProfileForSpaceOrDisplay()
            return
        }
        guard acceptsStartupFocus else { return }
        if let requested {
            // As the filter itself does when it runs, so the notch and the triggers module hear the Focus too.
            await announceFocusAtLaunch()
            guard acceptsStartupFocus else { return }
            await applyFocusFilterProfile(requested: requested)
        } else {
            await endFocusSession(atLaunch: true, startupID: revision == launchGate.choiceRevision ? startupID : nil)
        }
    }

    /// Applies the profile requested by a Focus Filter activation, and keeps the profile it switches away from.
    func applyFocusFilterProfile(
        requested idString: String? = UserDefaults.standard.string(forKey: "FocusFilterRequestedProfileID")
    ) async {
        guard ProfilesFeature.isOnInDefaults, let idString, let profileID = UUID(uuidString: idString) else { return }

        StartupProfile.cancelPending(on: self)
        applyCoordinator.endCondition(.focusRestore)
        // Read before anything below writes the active profile, and so the launch record.
        let inPlace = profileInPlace
        let session: FocusProfileSession
        switch FocusProfileSession.start(
            focusSessions.session,
            requested: profileID,
            inPlace: inPlace,
            choiceNow: focusChoice(place()),
            settingsOwner: profileSettingsOwner
        ) {
        case .keepYours:
            focusFilterActive = true
            diagLog.info("Focus Filter: your profile stays; not applying \(idString) over it")
            if let inPlace, activeProfileID == nil {
                adoptProfileAtLaunch(inPlace)
            }
            return
        case let .begin(started), let .carryOn(started):
            session = started
        }

        if let owned = focusSessions.session, owned.applied == profileID, owned.settingsOwner != nil,
           owned.settingsOwner == profileSettingsOwner, activeProfileID == nil,
           launchGate.record?.lastActiveProfileID == nil
        {
            focusFilterActive = true
            return
        }
        guard profileID != activeProfileID, !keepsLiveLayoutAtLaunch(profileID: profileID) else {
            focusSessions.set(session)
            focusFilterActive = true
            return
        }
        guard let appState else { return }

        diagLog.info("Focus Filter: applying profile \(idString)")
        do {
            let profile = try loadProfile(id: profileID)
            let key = applyCoordinator.episodes.key(for: profileID, source: .focus, condition: idString)
            let options = ProfileApplication.Options(previousProfileID: activeProfileID, origin: .automatic(key), onSettingsApplied: { [weak self] request in
                guard let self, applyCoordinator.episodes.state(for: key) != nil else { return }
                var owned = session
                owned.settingsOwner = request.attemptID
                focusSessions.set(owned)
                focusFilterActive = true
            })
            _ = ProfileApplication(manager: self, appState: appState).start(profile, options: options)
        } catch {
            diagLog.error("Focus Filter apply failed: \(error)")
        }
    }

    /// What a Focus filter notification led to, for a testing launch's log.
    nonisolated enum FocusSignalOutcome: Equatable {
        case requested(profileID: String)
        case ended(FocusProfileSession.End)
        case ignored

        /// The decision, naming a profile by its id only.
        var logDescription: String {
            switch self {
            case let .requested(profileID): "requested \(profileID)"
            case .ended(.keep): "keep"
            case .ended(.revertToBinding): "revertToBinding"
            case let .ended(.restore(id)): "restore \(id.uuidString)"
            case .ignored: "ignored"
            }
        }
    }

    /// Handles a Focus filter notification by asking the system which Focus filter is active. Only that answer applies a
    /// profile or ends the Focus's; a session left from before this launch can end too.
    @discardableResult
    func handleFocusFilterSignal() async -> FocusSignalOutcome {
        switch await focusFilterSignal.action(focusFilterActive: focusFilterActive || focusSessions.session != nil || applyCoordinator.episodes.hasCondition(from: .focus)) {
        case let .apply(profileID):
            await applyFocusFilterProfile(requested: profileID)
            return .requested(profileID: profileID)
        case .revert:
            return await .ended(endFocusSession(atLaunch: false))
        case .ignore:
            diagLog.debug("Focus Filter notification while no Focus Filter is active; ignoring it")
            return .ignored
        }
    }

    /// A Focus ended, now or while Rebrab was quit: FocusProfileSession.decide says what comes back. Returns that decision.
    @discardableResult
    func endFocusSession(atLaunch: Bool, startupID: UUID? = nil) async -> FocusProfileSession.End {
        guard manifestLoadError == nil else { return .keep }
        // Taken and cleared before any await, so a Focus start that runs after keeps its new session.
        let hadFocusRequest = applyCoordinator.episodes.hasCondition(from: .focus)
        applyCoordinator.endCondition(.focus)
        let session = focusSessions.take()
        let place = place()
        lastActiveSpaceKey = place.spaceKey
        focusFilterActive = false
        let inPlace = profileInPlace
        let profilesOn = ProfilesFeature.isOnInDefaults
        if hadFocusRequest, session == nil { return .keep }
        let end = FocusProfileSession.decide(
            session,
            profilesOn: profilesOn,
            inPlace: inPlace,
            choiceNow: focusChoice(place),
            settingsOwner: profileSettingsOwner,
            listed: { id in profiles.contains { $0.id == id } }
        )
        switch end {
        case .keep:
            diagLog.info("Focus ended: keeping the profile in place")
            if profilesOn, atLaunch, let inPlace, activeProfileID == nil {
                adoptProfileAtLaunch(inPlace)
            }
        case .revertToBinding:
            diagLog.info("Focus ended: applying the Space's or display's profile")
            await applyBindingAfterFocus(startupID: startupID)
        case let .restore(id):
            diagLog.info("Focus ended: restoring profile \(id.uuidString)")
            guard let appState, let meta = profiles.first(where: { $0.id == id }) else { return end }
            do {
                try trySwitchAutomatically(to: meta, on: appState, trigger: "the end of a Focus", source: .focusRestore)
            } catch {
                diagLog.error("Focus ended: restoring \(id.uuidString) failed, applying the Space's or display's profile: \(error)")
                await applyBindingAfterFocus()
            }
        }
        return end
    }

    /// The binding after a Focus is decided afresh: a Space or display episode that finished before the Focus mustn't
    /// suppress it (A-S6).
    private func applyBindingAfterFocus(startupID: UUID? = nil) async {
        applyCoordinator.endCondition(.space)
        applyCoordinator.endCondition(.display)
        await applyProfileForSpaceOrDisplay(startupID: startupID)
    }

    /// Makes the profile in place at quit the active one at a launch, through the launch gate, which keeps its live
    /// layout or applies it as the launch would.
    private func adoptProfileAtLaunch(_ id: UUID) {
        guard !keepsLiveLayoutAtLaunch(profileID: id), let appState, let meta = profiles.first(where: { $0.id == id }) else { return }
        switchAutomatically(to: meta, on: appState, trigger: "your profile from before the relaunch", source: .startup)
    }
}
