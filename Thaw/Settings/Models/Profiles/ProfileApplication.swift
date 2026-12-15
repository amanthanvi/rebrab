//
//  ProfileApplication.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import MenuBarModel
import ThawModuleKit

/// Executes a loaded profile, with its before-image secured before settings or layout effects.
@MainActor
struct ProfileApplication {
    let manager: ProfileManager
    let appState: AppState

    struct Options {
        var previousProfileID: UUID?
        var relaunchesApps = true
        var spacingRelaunchApproved = false
        var confirms = true
        var origin: ProfileApplyOrigin = .manual(.menu)
        var onSettingsApplied: ((ProfileApplyRequest) -> Void)?
        var onReadableRetryCompletion: ((ProfileApplyResult) -> Void)?
        /// False for a retry whose first attempt was admitted and announced the switch already (N6).
        var announcesWillApply = true
    }

    private enum Admission {
        case settingsOnly
        case arrangement(LayoutBackups.BackupLease, Arrangement)
        case refused(ProfileApplyResult.Refusal)
    }

    #if DEBUG
        /// What a hosted test has no layout engine or bar for. The before-apply backup itself is the production one
        /// (reason, drawn rule, lease), saved into backupFolder (B-3).
        @MainActor
        struct TestInput {
            let preflight: () -> ProfileApplyResult.Refusal?
            var backupFolder: URL
            /// The bar read the capture uses; nil reads as an unreadable bar.
            var places: LayoutBackups.Places = { _ in [:] }
            /// What the capture saves in place of the hosted test's empty layout.
            var seed: LayoutBackup? = ProfileApplication.TestInput.seed
            /// Runs just before the backup, to hold an apply there.
            var beforeBackup: (() async -> Void)?
            var verify: (() async -> ProfileApplyResult.LayoutVerdict)?

            static let seed = LayoutBackups.backup(
                itemSectionMap: [:],
                itemOrder: ["visible": ["com.example.before:Before"]],
                pinnedHidden: [],
                pinnedAlwaysHidden: [],
                table: nil,
                reason: .beforeProfileApply,
                build: "test"
            )
        }

        @TaskLocal static var testInput: TestInput?
    #endif

    @TaskLocal static var triggerRequestID: String?

    var coordinator: ProfileApplyCoordinator { manager.applyCoordinator }

    func start(
        _ profile: Profile, options: Options, from start: ProfileApplyEpisode.Start = .condition
    ) -> Task<ProfileApplyResult, Never> {
        let request = ProfileApplyRequest(attemptID: UUID(), profileID: profile.id, origin: options.origin)
        var episode: ProfileApplyEpisode.Key?
        if case let .automatic(key) = request.origin {
            let episodes = coordinator.episodes
            if start == .condition {
                guard episodes.register(key, triggerRequestID: Self.triggerRequestID) else {
                    return Task { request.result(layout: .superseded) }
                }
                coordinator.discardReadableRetries { $0.source == key.source && $0 != key }
            }
            guard episodes.begin(request, from: start) else {
                if let existing = coordinator.task(for: request.origin) { return existing }
                if let previous = coordinator.pendingRetry(for: key) { return Task { previous } }
                if case let .finished(previous) = episodes.state(for: key) { return Task { previous } }
                return Task { request.result(layout: .refused(.barUnreadableBeforeBackup)) }
            }
            episode = key
        }
        let currentEpisode = episode
        let confirms = manager.applyStarting(profile, confirms: options.confirms)
        let startingPlace = manager.place()
        return coordinator.start(for: request) { request in
            var result = await LayoutBackups.$automatic.withValue(currentEpisode != nil) {
                await apply(profile, request: request, options: options, confirms: confirms)
            }
            if let currentEpisode, !finishEpisode(currentEpisode, result: result, profile: profile, options: options, startingPlace: startingPlace),
               result.retryPending
            {
                // The episode was replaced meanwhile, so no retry comes: the notice drops its promise.
                result.retryPending = false
                if let message = result.notice { coordinator.reviseNotice(for: result.attemptID, message: message) }
            }
            if start == .readableSettle { options.onReadableRetryCompletion?(result) }
            return result
        }
    }
}

extension ProfileApplication {
    private func finishEpisode(
        _ key: ProfileApplyEpisode.Key,
        result: ProfileApplyResult,
        profile: Profile,
        options: Options,
        startingPlace: (spaceKey: String?, displayUUID: String?)
    ) -> Bool {
        guard coordinator.episodes.finish(result) else { return false }
        if coordinator.episodes.isWaitingForReadableSettle(key) {
            coordinator.retryAfterNextReadableSettle(key, result: result) { [weak manager, weak appState] in
                guard let manager, let appState, ProfilesFeature.isOnInDefaults,
                      Self.conditionHolds(key.source, startingPlace: startingPlace, now: manager.place())
                else { return false }
                var retry = options
                // A first attempt refused in the lane was admitted and announced the switch, so Scripts' hooks don't run again.
                retry.announcesWillApply = !result.settings.wereApplied
                _ = ProfileApplication(manager: manager, appState: appState).start(profile, options: retry, from: .readableSettle)
                return true
            } discard: {
                options.onReadableRetryCompletion?(
                    ProfileApplyRequest(attemptID: result.attemptID, profileID: result.profileID, origin: result.origin).result(layout: .superseded)
                )
            }
        } else if result.fullyApplied {
            ProfileSettleReapply.Record().lastSettledProfileID = profile.id
        }
        return true
    }

    private func apply(
        _ profile: Profile, request: ProfileApplyRequest, options: Options, confirms: Bool
    ) async -> ProfileApplyResult {
        guard !Task.isCancelled else { return request.result(layout: .superseded) }
        let admission = await prepare(profile)
        let lease: LayoutBackups.BackupLease?
        switch admission {
        case let .refused(reason):
            return await refused(reason, profile: profile, request: request)
        case let .arrangement(before, arrangement):
            if let refusal = readinessRefusal(unreadable: .barUnreadableBeforeBackup)
                ?? (arrangement.stillMatches(Arrangement(manager: manager, appState: appState)) ? nil : .layoutRefused)
            {
                await LayoutBackups.BackupWriter.shared.release(before)
                return await refused(refusal, profile: profile, request: request)
            }
            lease = before
        case .settingsOnly:
            lease = nil
        }
        let featureAllowsApply = switch request.origin {
        case .manual: true
        case .automatic: ProfilesFeature.isOnInDefaults
        }
        guard featureAllowsApply, coordinator.admit(request) else {
            if let lease { await LayoutBackups.BackupWriter.shared.release(lease) }
            return request.result(layout: .superseded)
        }
        let event = announceAdmitted(profile, admission: admission, options: options)
        manager.activeProfileID = nil
        let ownership = manager.settingsOwnership(for: request)
        coordinator.settingsOwnership = ownership
        manager.launchGate.record?.settingsOwnership = ownership
        let relaunch = manager.applySnapshot(
            profile, to: appState, relaunchesApps: options.relaunchesApps, spacingRelaunchApproved: options.spacingRelaunchApproved
        )
        let warnings = appState.notchSuite.applyNotchPart(of: profile)
        let settings = ProfileApplyResult.Settings.applied(notchWarnings: warnings)
        options.onSettingsApplied?(request)
        let completion = await finishLayout(profile, admission: admission, relaunch: relaunch, request: request)
        return await complete(profile, request: request, event: event, layout: completion, settings: settings, lease: lease, confirms: confirms)
    }

    /// What an admitted attempt does before its effects: a settings-only apply stops an in-flight swap, and the switch is
    /// announced, once per condition (N6).
    private func announceAdmitted(_ profile: Profile, admission: Admission, options: Options) -> ProfileSwitch {
        if case .settingsOnly = admission { appState.menuBarManager.stopSwap() }
        let event = switchEvent(profile, previousID: options.previousProfileID ?? manager.activeProfileID)
        if options.announcesWillApply { ProfileSwitchAnnouncer.post(.willApply, event) }
        return event
    }

    private func refused(_ reason: ProfileApplyResult.Refusal, profile: Profile, request: ProfileApplyRequest) async -> ProfileApplyResult {
        guard !Task.isCancelled, coordinator.ownsPreflight(request) else { return request.result(layout: .superseded) }
        // A manual pick supersedes waiting retries even when it can't be applied. An admitted apply keeps running.
        if case .manual = request.origin { coordinator.discardReadableRetries() }
        var result = request.result(layout: .refused(reason))
        result.retryPending = isWaitingRetry(result)
        await publishNotice(for: profile, result: result)
        return result
    }

    /// Decided before the notice is published, by the rule the episode applies when it finishes.
    private func isWaitingRetry(_ result: ProfileApplyResult) -> Bool {
        guard case let .automatic(key) = result.origin, case .running(_, false) = coordinator.episodes.state(for: key) else { return false }
        return ProfileApplyEpisode.waitsForReadableSettle(result)
    }

    private func complete(
        _ profile: Profile,
        request: ProfileApplyRequest,
        event: ProfileSwitch,
        layout: (verdict: ProfileApplyResult.LayoutVerdict, correctedSpacers: Bool),
        settings: ProfileApplyResult.Settings,
        lease: LayoutBackups.BackupLease?,
        confirms: Bool
    ) async -> ProfileApplyResult {
        guard !Task.isCancelled, coordinator.ownsEffects(request) else {
            if let lease { await LayoutBackups.BackupWriter.shared.release(lease) }
            return request.result(settings: settings, layout: .superseded)
        }
        var result = request.result(settings: settings, layout: layout.verdict, backupURL: lease?.url)
        result.retryPending = isWaitingRetry(result)
        if result.fullyApplied { manager.activeProfileID = profile.id }
        let tag = coordinator.episodes.triggerTag(for: result.origin)
        ProfileSwitchConfirmation.complete(
            result, event: event, requested: confirms, spacersKeptVisible: layout.correctedSpacers, triggerRequestID: tag
        )
        await publishNotice(for: profile, result: result, lease: lease)
        return result
    }

    private func prepare(_ profile: Profile) async -> Admission {
        let current = Arrangement(manager: manager, appState: appState)
        guard ProfileArrangementRequest.needsAdmission(profile, current: current.fields) else { return .settingsOnly }
        if let refusal = preflight() { return .refused(refusal) }
        let backup = await backupBeforeApply()
        if let url = backup.recoverableURL, let lease = backup.lease, LayoutBackups.canonical(url) == lease.url {
            return .arrangement(lease, current)
        }
        if let lease = backup.lease { await LayoutBackups.BackupWriter.shared.release(lease) }
        // A lost grant while capturing is terminal and still gets the required backup notice.
        if case .barUnreadable = backup { return .refused(.barUnreadableBeforeBackup) }
        return .refused(.backupUnavailable)
    }

    private func preflight() -> ProfileApplyResult.Refusal? {
        #if DEBUG
            if let input = Self.testInput { return input.preflight() }
        #endif
        return ProfileLayoutPreflight.refusal(in: appState)
    }

    private func readinessRefusal(unreadable: ProfileApplyResult.Refusal) -> ProfileApplyResult.Refusal? {
        if let refusal = preflight() { return refusal }
        return Self.barIsUnreadable(inLane: unreadable == .barUnreadableInLane, readability: appState.itemManager.barReadability)
            ? unreadable : nil
    }

    private func backupBeforeApply() async -> LayoutBackups.CaptureAndSaveOutcome {
        var folder: URL?
        var places: LayoutBackups.Places = { LayoutBackups.barPlaces(of: $0) }
        #if DEBUG
            if let input = Self.testInput {
                folder = input.backupFolder
                places = input.places
                await input.beforeBackup?()
                if let seed = input.seed, LayoutBackups.asked?.seed == nil {
                    // A record of its own, so the caller's keeps no seed; the reasons asked for still reach it (N5).
                    let requests = LayoutBackups.BackupRequests()
                    requests.seed = seed
                    let caller = LayoutBackups.asked
                    let outcome = await LayoutBackups.$asked.withValue(requests) {
                        await LayoutBackups.makeBeforeWaiting(.beforeProfileApply, appState: appState, in: folder, acquireLease: true, places: places)
                    }
                    caller?.reasons += requests.reasons
                    return outcome
                }
            }
        #endif
        return await LayoutBackups.makeBeforeWaiting(.beforeProfileApply, appState: appState, in: folder, acquireLease: true, places: places)
    }

    private func finishLayout(
        _ profile: Profile, admission: Admission, relaunch: Bool, request: ProfileApplyRequest
    ) async -> (verdict: ProfileApplyResult.LayoutVerdict, correctedSpacers: Bool) {
        let waveEnded = await ProfileManager.runSpacingWave(
            on: appState.itemManager,
            apply: ProfileManager.spacingApply(appState: appState, relaunchApps: relaunch),
            onError: { manager.diagLog.error("spacingRelaunch: applyOffset failed: \(DiagnosticLogger.errorCode($0))") }
        )
        guard waveEnded, !Task.isCancelled, coordinator.ownsEffects(request) else { return (.interrupted, false) }
        guard case let .arrangement(_, before) = admission else { return (.notRequested, false) }
        let verifier = ProfileLayoutLiveVerification(appState: appState, profile: profile, expectedPlace: before.place)
        let report = LayoutApplyReport(recheckAdmission: {
            guard coordinator.ownsEffects(request), manager.place() == before.place else { return .layoutRefused }
            if let refusal = readinessRefusal(unreadable: .barUnreadableInLane) { return refusal }
            appState.menuBarManager.stopSwap()
            ProfileArrangementRequest.applyPreferences(profile, to: appState)
            return nil
        })
        report.setVerification { [weak report] in
            guard let report else { return .unverified(limits: []) }
            #if DEBUG
                if let verify = Self.testInput?.verify { return await verify() }
            #endif
            return await verifier.verdict(report: report)
        }
        let ran = await report.apply(profile.menuBarLayout, using: appState.itemManager)
        if Task.isCancelled || report.superseded || manager.place() != before.place { return (.interrupted, false) }
        guard ran else { return (.refused(report.profileAdmissionRefusal ?? .layoutRefused), false) }
        return (report.profileVerdict ?? .unverified(limits: []), !report.spacersKeptVisible.isEmpty)
    }

    private func switchEvent(_ profile: Profile, previousID: UUID?) -> ProfileSwitch {
        let previousName = manager.profiles.first { $0.id == previousID }?.name
        return ProfileSwitch(profileID: profile.id, profileName: profile.name, previousProfileID: previousID, previousProfileName: previousName)
    }

    private func publishNotice(
        for profile: Profile, result: ProfileApplyResult, lease: LayoutBackups.BackupLease? = nil
    ) async {
        if case .automatic = result.origin, case .refused(.layoutUnreadable) = result.layout,
           ProfileLayoutHold.automaticRefusalsLogged.insert(profile.id).inserted
        {
            ProfileLayoutHold.diagLog.notice("An automatic profile apply was refused: the saved layout can't be read")
        }
        let message = result.notice
        let notice = message.map {
            ProfileApplyCoordinator.Notice(
                attemptID: result.attemptID, profileID: profile.id, profileName: profile.name, message: $0, canApplyAgain: !result.fullyApplied
            )
        }
        let held = Self.noticeKeepsBackup(result) ? lease : nil
        if held == nil, let lease { await LayoutBackups.BackupWriter.shared.release(lease) }
        await coordinator.updateNotice(for: result.attemptID, notice: notice) {
            if let held { await LayoutBackups.BackupWriter.shared.release(held) }
        }
        if let message, case let .manual(entry) = result.origin, entry != .profilesPage,
           coordinator.notice?.attemptID == result.attemptID, !Task.isCancelled
        {
            RebrabHUD.show(symbol: "exclamationmark.triangle", text: "\(message)")
        }
    }
}

private extension ProfileApplication {
    struct Arrangement {
        let place: (spaceKey: String?, displayUUID: String?)
        let sections: [String: MenuBarSectionName]
        let order: [MenuBarSectionName: [String]]
        let pins: Set<String>
        let alwaysHiddenPins: Set<String>
        let groups: MenuBarItemGroupSet
        let alwaysHiddenEnabled: Bool
        let newItemsPlacement: MenuBarItemManager.NewItemsPlacement

        init(manager: ProfileManager, appState: AppState) {
            place = manager.place()
            let controller = appState.menuBarManager.sectionController
            sections = controller.sectionAssignment
            order = controller.sectionItemOrder
            pins = appState.itemManager.pinnedHiddenBundleIDs
            alwaysHiddenPins = appState.itemManager.pinnedAlwaysHiddenBundleIDs
            groups = appState.itemGroupManager.groupSet
            alwaysHiddenEnabled = appState.settings.layout.enableAlwaysHiddenSection
            newItemsPlacement = appState.itemManager.newItemsPlacement
        }

        func stillMatches(_ other: Arrangement) -> Bool {
            place == other.place && sections == other.sections && order == other.order
                && pins == other.pins && alwaysHiddenPins == other.alwaysHiddenPins
                && groups == other.groups && alwaysHiddenEnabled == other.alwaysHiddenEnabled
                && newItemsPlacement == other.newItemsPlacement
        }

        var fields: ProfileArrangementRequest.Current {
            .init(
                pinnedHidden: pins,
                pinnedAlwaysHidden: alwaysHiddenPins,
                groups: groups,
                alwaysHiddenEnabled: alwaysHiddenEnabled,
                newItemsPlacement: newItemsPlacement
            )
        }
    }
}
