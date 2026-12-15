//
//  NativeAppHidingExperiment.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Observation

/// What happens to the user's choice of native hiding when it cannot start.
nonisolated enum NativeHidingStart {
    /// A start that fails at launch keeps the choice. The read can fail then for reasons the user did
    /// nothing to cause, such as a grant that did not resume after an update, and switching the choice
    /// off silently loses it. The session falls back to the usual hiding and Settings says why.
    /// A start the user just asked for goes back to off, so the switch shows what is running.
    static func keepsChoice(afterFailedStartAtLaunch isLaunch: Bool) -> Bool {
        isLaunch
    }

    /// What Settings says after a start the user asked for fails. The choice going back to Standard
    /// would otherwise look like the picker ignoring the click.
    static func failureNotice(reason: String?) -> String {
        let reason = reason ?? String(localized: "macOS gave no reason.")
        return String(localized: "Per-app hiding didn't start, so \(Constants.displayName) is using Standard: \(reason)")
    }

    /// Why this session uses Standard while Native stays chosen, or nil when Native is running.
    /// An unreadable record has its own notice with the way out, so it gives no reason here.
    static func fallbackReason(
        nativeChosen: Bool,
        isActive: Bool,
        journalNeedsAttention: Bool,
        lastError: String?
    ) -> String? {
        guard nativeChosen, !isActive, !journalNeedsAttention else { return nil }
        return lastError
    }

    /// The hiding method can change only while native hiding is able to act on the change.
    static func allowsMethodChange(journalNeedsAttention: Bool) -> Bool {
        !journalNeedsAttention
    }
}

/// Follows the switch for the Per-app ("Native") hiding method (ADR 0014,
/// Decision 3, Hide): turning it on asks for Control Center's app list when
/// this build has no grant for it, then switches MenuBarMechanism to
/// Per-app; turning it off replays the Per-app journal first and switches back
/// to Standard. Only one backend is ever active.
@MainActor
@Observable
final class NativeAppHidingExperiment {
    /// Why a start fails without the Control Center grant.
    static let unavailableReason = String(
        localized: "Per-app hiding needs access to Control Center's app list (“group.com.apple.controlcenter.plist”)."
    )

    @ObservationIgnored private let mechanism: MenuBarMechanism

    init(mechanism: MenuBarMechanism = .shared) {
        self.mechanism = mechanism
    }

    var isActive: Bool {
        mechanism.isLiveSystemAllowed && mechanism.mode == .perApp
    }

    /// Why the last start failed, or nil before any start.
    private(set) var lastError: String?

    /// Why the last start the user asked for failed, until they try Native again.
    private(set) var failedStartNotice: String?
    /// Says in the log when a start of Per-app stops for want of the grant, once per change (#274).
    @ObservationIgnored var startFallbackLog = PerAppFallbackLog(point: .start)

    /// Apps the user switched off in System Settings, as of the last refresh:
    /// isAllowed false in Control Center's list and not switched off by Rebrab.
    private(set) var userSwitchedOffBundleIDs: Set<String> = []

    /// Reads which of these items' apps are switched off in System Settings.
    /// Needs the Control Center grant; without it the last answer stays.
    func refreshUserSwitchedOffApps(among items: [MenuBarItem]) {
        guard mechanism.isLiveSystemAllowed, mechanism.grantState(.tracked).isUsableForWrites,
              let tracked = try? mechanism.withAccess(.tracked, { try mechanism.control.allowance.read() })
        else { return }
        guard let ours = mechanism.journal.map({ Set($0.tracked.keys) }) else { return }
        let bundles = Set(items.compactMap(\.tag.namespace.bundleIdentifier))
        let off = Set(bundles.filter { tracked.isAllowed(bundleID: $0) == false }).subtracting(ours)
        if off != userSwitchedOffBundleIDs {
            userSwitchedOffBundleIDs = off
        }
    }

    /// Takes the app's answer, for the settings process: it previews the Thaw Bar and never opens one.
    func mirrorUserSwitchedOffApps(_ bundleIDs: Set<String>) {
        if bundleIDs != userSwitchedOffBundleIDs {
            userSwitchedOffBundleIDs = bundleIDs
        }
    }

    /// Apps Native hiding had switched off when the current reveal began. The reveal switches them
    /// back on, and macOS decides where they appear.
    @ObservationIgnored private(set) var switchedOnForReveal: Set<String> = []

    /// Read before the reveal switches the apps back on, after which none read as hidden. A reveal
    /// that widens one already on screen keeps the apps the first one switched on.
    func noteRevealStarting(hiddenBundleIDs: Set<String>, alreadyRevealed: Bool) {
        switchedOnForReveal = alreadyRevealed ? switchedOnForReveal.union(hiddenBundleIDs) : hiddenBundleIDs
    }

    /// True while apps hidden in an earlier session could not be shown again at launch.
    var previousSessionRecoveryFailed: Bool {
        false
    }

    /// True while the record of the apps hidden natively exists but can't be read.
    var journalNeedsAttention: Bool {
        mechanism.isLiveSystemAllowed && mechanism.journalIsQuarantined
    }

    /// Offers apps an older version may have left switched off. With no
    /// reader for the system list there are never any candidates.
    let restoreOffer = HiddenAppsRestoreOffer(environment: .init(
        findCandidates: { [] },
        showApps: { _ in [] },
        isAnswered: { Defaults.bool(forKey: .hasAnsweredHiddenAppsRestoreOffer) },
        markAnswered: { Defaults.set(true, forKey: .hasAnsweredHiddenAppsRestoreOffer) }
    ))

    @ObservationIgnored private var observationTask: Task<Void, Never>?
    @ObservationIgnored private weak var settings: LayoutSettings?

    deinit {
        observationTask?.cancel()
    }

    func start(controller _: any MenuBarSectionControlling, settings: LayoutSettings) {
        self.settings = settings
        observationTask?.cancel()
        observationTask = Task { [weak self, weak settings] in
            guard let settings else { return }
            // The first value is the stored choice as the app starts; later ones are the user's.
            var isLaunch = true
            for await enabled in Observations({ settings.enableNativeAppHiding }) {
                guard !Task.isCancelled, let self else { return }
                defer { isLaunch = false }
                if enabled {
                    await enable(settings: settings, isLaunch: isLaunch)
                } else {
                    await disable(settings: settings, isLaunch: isLaunch)
                }
            }
        }
    }

    /// Accepts that an unreadable journal was moved aside (the journal stays on
    /// disk, renamed), so Per-app and the order writes may run again.
    func setAsideUnreadableRecord() throws {
        mechanism.acknowledgeJournalQuarantine()
    }

    func enable(settings: LayoutSettings, isLaunch: Bool) async {
        guard mechanism.isLiveSystemAllowed else { return }
        failedStartNotice = nil
        // Asked for only when Per-app is chosen, never at launch.
        if !mechanism.grantState(.tracked).isUsableForWrites, !isLaunch {
            mechanism.requestGrant(.tracked)
        }
        let grant = mechanism.grantState(.tracked)
        startFallbackLog.note(grant)
        if grant.isUsableForWrites, await mechanism.setMode(.perApp) {
            lastError = nil
            return
        }
        lastError = mechanism.lastHidingError ?? Self.unavailableReason
        guard !NativeHidingStart.keepsChoice(afterFailedStartAtLaunch: isLaunch) else { return }
        failedStartNotice = NativeHidingStart.failureNotice(reason: lastError)
        settings.enableNativeAppHiding = false
    }

    /// Back to Standard once the tracked grant is usable. Standard takes over concealment
    /// before replay switches on protected apps. Without the grant, Per-app stays on.
    private func disable(settings: LayoutSettings, isLaunch: Bool) async {
        guard mechanism.isLiveSystemAllowed, mechanism.mode == .perApp else { return }
        if await mechanism.setMode(.standard) {
            lastError = nil
            return
        }
        if !isLaunch {
            mechanism.requestGrant(.tracked)
            if await mechanism.setMode(.standard) {
                lastError = nil
                return
            }
        }
        lastError = mechanism.lastHidingError
        failedStartNotice = mechanism.lastHidingError
        if !isLaunch {
            settings.enableNativeAppHiding = true
        }
    }

    func prepareForTermination() {
        observationTask?.cancel()
    }
}
