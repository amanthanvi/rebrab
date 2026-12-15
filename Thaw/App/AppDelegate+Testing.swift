//
//  AppDelegate+Testing.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation

extension AppDelegate {
    /// Debug builds only, with `-RebrabSkipOnboardingForTesting YES`: skips onboarding and runs the
    /// full bootstrap as if the required grants were there, overriding a chosen Reduced Mode. Calls
    /// that need Accessibility fail when it isn't granted; on a Mac that has granted it, this is an
    /// ordinary live launch. Returns whether it launched; Release builds always return false.
    func launchSkippingOnboardingForTesting() -> Bool {
        #if DEBUG
            guard TestingLaunchOptions.skipsOnboarding else { return false }
            appState.permissions.diagLog.warning(
                "Testing launch: skipping onboarding, Accessibility granted=\(appState.permissions.accessibility.hasPermission)"
            )
            appState.launch(withPermissions: true)
            openSettingsPaneForTesting()
            openSearchForTesting()
            revealSystemBarForTesting()
            measureFullScreenSignalForTesting()
            seedProfilesForTesting()
            spotlightItemForTesting()
            pressOwnerlessForTesting()
            runFocusForTesting()
            return true
        #else
            return false
        #endif
    }

    /// Debug builds only, with `-RebrabOpenSettingsPane <pane>`: opens Settings on that pane, as a
    /// click on the app's icon would open it on the last pane. Release builds never do.
    func openSettingsPaneForTesting() {
        #if DEBUG
            guard let pane = TestingLaunchOptions.openSettingsPane else { return }
            appState.diagLog.warning("Testing launch: opening Settings on \(pane.rawValue)")
            appState.navigationState.settingsNavigationIdentifier = pane
            openSettingsWindow()
        #endif
    }

    /// Debug builds only, with `-RebrabSpotlightItem <identifier>`: 8 s after launch, once items are listed, outlines that
    /// item on the bar as hovering its Layout tile does (MB-LAY-010), logs whether it could, and puts the outline out after
    /// `TestingLaunchOptions.spotlightHold`. An item that isn't drawn (hidden, overflowed) gets none. Release builds never do.
    func spotlightItemForTesting() {
        #if DEBUG
            guard let identifier = TestingLaunchOptions.spotlightItemIdentifier else { return }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(8))
                guard let self else { return }
                guard let spotlighting = MenuBarPresentationProvider.itemSpotlighting, spotlighting.isSupported else {
                    appState.diagLog.warning("Testing launch: no item spotlighting here")
                    return
                }
                let landed = await spotlighting.setItemSpotlighted(true, forItemIdentifier: identifier)
                appState.diagLog.warning("Testing launch: spotlight on \(identifier): \(landed ? "outlined" : "not outlined")")
                guard landed else { return }
                try? await Task.sleep(for: TestingLaunchOptions.spotlightHold)
                await spotlighting.setItemSpotlighted(false, forItemIdentifier: identifier)
                appState.diagLog.warning("Testing launch: spotlight on \(identifier) put out")
            }
        #endif
    }

    /// Debug builds only, with `-RebrabPressOwnerlessOnStart <identifier>`: checks each second, for
    /// `TestingLaunchOptions.pressOwnerlessWait`, whether that item is listed as an ownerless snapshot (#231), and presses it once it is,
    /// as Search's click does. Logs the press and its outcome, or that none was listed. Release builds never do.
    func pressOwnerlessForTesting() {
        #if DEBUG
            guard let identifier = TestingLaunchOptions.pressOwnerlessIdentifier else { return }
            let key = SectionLayoutRecord.key(identifier)
            Task { @MainActor [weak self] in
                let start = ContinuousClock.now
                while start.duration(to: .now) < TestingLaunchOptions.pressOwnerlessWait {
                    try? await Task.sleep(for: .seconds(1))
                    guard let self else { return }
                    let item = appState.itemManager.managedItems.first {
                        RebrabSectionController.isOwnerless($0) && SectionLayoutRecord.key($0.canonicalIdentifier) == key
                    }
                    guard let item else { continue }
                    appState.diagLog.warning("Testing launch: pressing the ownerless snapshot for \(identifier)")
                    let outcome = await appState.itemManager.activate(item: item, on: nil)
                    appState.diagLog.warning("Testing launch: the press for \(identifier) ended \(String(describing: outcome))")
                    return
                }
                self?.appState.diagLog.warning("Testing launch: no ownerless snapshot for \(identifier) was listed")
            }
        #endif
    }

    /// Debug builds only, with `-RebrabOpenSearchOnStart <query>`: opens Search with the query typed in, a moment after
    /// launch so the item list is there; showing it selects the first result. Release builds never do.
    func openSearchForTesting() {
        #if DEBUG
            guard let query = TestingLaunchOptions.openSearchQuery else { return }
            appState.diagLog.warning("Testing launch: opening Search with a \(query.count)-character query")
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3))
                self?.appState.menuBarManager.searchPanel.show(query: query)
            }
        #endif
    }

    /// Debug builds only, with `-RebrabMeasureFullScreenSignalAfter <seconds>`: times one cold and one cached drawn-bar check
    /// on the main display, then counts the full-screen check's reads over a minute, and logs both. Release builds never do.
    func measureFullScreenSignalForTesting() {
        #if DEBUG
            guard let delay = TestingLaunchOptions.measureFullScreenSignalDelay else { return }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: delay)
                guard let self, let screen = NSScreen.screens.first else { return }
                let clock = ContinuousClock()
                FullScreenSpaceSignal.cache.invalidate()
                let reads = FullScreenSpaceSignal.cache.reads
                var drawn: Bool?
                let cold = clock.measure { drawn = screen.isSystemMenuBarDrawn() }
                let asked = FullScreenSpaceSignal.cache.reads - reads
                let cached = clock.measure { _ = screen.isSystemMenuBarDrawn() }
                appState.diagLog.warning(
                    "Testing launch: drawn-bar check \(String(describing: drawn)), cold \(cold) (apps asked \(asked)), cached \(cached) (apps asked \(FullScreenSpaceSignal.cache.reads - reads - asked))"
                )
                let (startReads, startMessages) = (FullScreenSpaceSignal.cache.reads, FullScreenSpaceSignal.messagesSent)
                try? await Task.sleep(for: .seconds(60))
                appState.diagLog.warning(
                    "Testing launch: over a minute the full-screen check asked apps \(FullScreenSpaceSignal.cache.reads - startReads) times and sent \(FullScreenSpaceSignal.messagesSent - startMessages) Accessibility messages"
                )
            }
        #endif
    }

    /// Debug builds only, with `-RebrabSeedProfilesForTesting "<names>"`: once the first items are listed (or after 30 s), saves the
    /// current setup as a profile under each name, the last one active, as Create does; only into an empty profile list. When
    /// exactly those profiles are already saved (a later launch of the same check), switches to the last one instead.
    /// Release builds never do.
    func seedProfilesForTesting() {
        #if DEBUG
            let names = TestingLaunchOptions.seedProfileNames
            guard !names.isEmpty else { return }
            Task { @MainActor [weak self] in
                for _ in 0 ..< 60 {
                    guard let self, appState.itemManager.itemCache.managedItems.isEmpty else { break }
                    try? await Task.sleep(for: .milliseconds(500))
                }
                guard let self else { return }
                let manager = appState.profileManager
                switch TestingLaunchOptions.seedStep(saved: manager.profiles.map(\.name), names: names) {
                case .seed: break
                case .switchToLast:
                    switchToSeededProfile(named: names.last)
                    return
                case .refuse:
                    appState.diagLog.warning("Testing launch: \(manager.profiles.count) other profile(s) already saved; seeding none")
                    return
                }
                guard !appState.itemManager.itemCache.managedItems.isEmpty else {
                    appState.diagLog.warning("Testing launch: no items listed yet; seeding no profiles")
                    return
                }
                saveSeededProfiles(names)
            }
        #endif
    }

    #if DEBUG
        /// Saves the current setup under each name, the last one active, as Create does.
        private func saveSeededProfiles(_ names: [String]) {
            let manager = appState.profileManager
            for name in names {
                do {
                    try manager.selectWithoutApplying(manager.saveProfile(name: name, from: appState), origin: .create)
                } catch {
                    appState.diagLog.warning("Testing launch: couldn't save a seeded profile: \(error.localizedDescription)")
                    return
                }
            }
            appState.diagLog.warning("Testing launch: saved the current setup as \(names.count) profile(s); the last is active")
        }

        /// A relaunch starts with no profile active, so a check that needs one in force switches to it, as a pick in Profiles
        /// does: applied, and announced to the modules. It never restarts apps.
        private func switchToSeededProfile(named name: String?) {
            let manager = appState.profileManager
            guard let id = manager.profiles.first(where: { $0.name == name })?.id else { return }
            do {
                _ = try manager.switchToProfile(id: id, on: appState, relaunchesApps: false)
                appState.diagLog.warning("Testing launch: the seeded profiles were already saved; switched to the last")
            } catch {
                appState.diagLog.warning("Testing launch: couldn't switch to a seeded profile: \(error.localizedDescription)")
            }
        }
    #endif

    /// Debug builds only, with `-RebrabFocusProfileForTesting "<name>"`: once the launch's own profile switch is done (or
    /// after 30 s), and `TestingLaunchOptions.focusStartDelay` later, a Focus asking for that profile starts as a real one
    /// does, then ends after `-RebrabFocusEndAfter` seconds. Release builds never do.
    func runFocusForTesting() {
        #if DEBUG
            guard let focus = TestingLaunchOptions.focusForTesting else { return }
            Task { @MainActor [weak self] in
                for _ in 0 ..< 60 {
                    guard let self, appState.profileManager.launchGate.isLaunching else { break }
                    try? await Task.sleep(for: .milliseconds(500))
                }
                try? await Task.sleep(for: TestingLaunchOptions.focusStartDelay)
                await self?.focusForTesting(focus)
            }
        #endif
    }

    #if DEBUG
        /// The testing Focus: the Focus read answers the profile's id, then none, and each answer runs through
        /// handleFocusFilterSignal, as the system's notification does. The system's Focus, its read and its notifications are
        /// left alone; the system's read is put back at the end. Each step logs its decision, naming profiles by id.
        private func focusForTesting(_ focus: TestingLaunchOptions.FocusForTesting) async {
            let manager = appState.profileManager
            guard let id = manager.profiles.first(where: { $0.name == focus.profileName })?.id else {
                appState.diagLog.warning("Testing launch: no profile has the testing Focus's name; no Focus started")
                return
            }
            guard !manager.focusFilterActive, manager.focusSessions.session == nil else {
                appState.diagLog.warning("Testing launch: a Focus is already on; no testing Focus started")
                return
            }
            var answer: String? = id.uuidString
            let system = manager.focusFilterSignal
            manager.focusFilterSignal = FocusFilterSignal { answer }
            defer { manager.focusFilterSignal = system }
            appState.diagLog.warning("Testing launch: Focus for testing starts; in place \(manager.profileInPlace?.uuidString ?? "none")")
            let started = await manager.handleFocusFilterSignal()
            appState.diagLog.warning(
                "Testing launch: Focus for testing started: \(started.logDescription); active \(manager.activeProfileID?.uuidString ?? "none")"
            )
            try? await Task.sleep(for: focus.endAfter)
            answer = nil
            let ended = await manager.handleFocusFilterSignal()
            appState.diagLog.warning(
                "Testing launch: Focus for testing ended: \(ended.logDescription); active \(manager.activeProfileID?.uuidString ?? "none")"
            )
        }
    #endif

    /// Debug builds only, with `-RebrabRevealSystemBarAfter <seconds>`: runs the reveal-system-bar hotkey's action after
    /// that delay and logs whether the bar came down. Release builds never do.
    func revealSystemBarForTesting() {
        #if DEBUG
            guard let delay = TestingLaunchOptions.revealSystemBarDelay else { return }
            appState.diagLog.warning("Testing launch: the system menu bar's reveal runs in \(delay)")
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: delay)
                guard let self else { return }
                let provider = MenuBarPresentationProvider.current
                guard provider.isSupported else {
                    appState.diagLog.warning("Testing launch: reveal not available on this version of macOS")
                    return
                }
                let revealed = await provider.revealSystemMenuBar()
                appState.diagLog.warning("Testing launch: reveal of the system menu bar returned \(revealed)")
            }
        #endif
    }
}
