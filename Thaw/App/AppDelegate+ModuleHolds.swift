//
//  AppDelegate+ModuleHolds.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import ThawModuleKit

/// The rebrab:// requests that keep items or the hidden section shown for a module, and let go again, and the
/// ones that start and stop the Spaces report and the Now Playing file for a module.
extension AppDelegate {
    func handleHoldRoute(_ route: SettingsURIRoute, sender senderIdentity: SettingsURISender) {
        let sender = senderIdentity.bundleIdentifier
        // Creating the item holds installs the hook that lets go of a module's holds when it quits, so a
        // section hold made first is released too.
        _ = heldItemReveals
        switch route {
        case let .revealItem(bundle, itemID, hold):
            handleRevealItemRequest(bundle: bundle, itemID: itemID, hold: hold, sender: sender)
        case let .releaseItem(bundle, itemID):
            handleReleaseItemRequest(bundle: bundle, itemID: itemID, sender: sender)
        case let .revealSection(hold):
            handleRevealSectionRequest(hold: hold, sender: sender)
        case .releaseSection:
            HeldSectionReveals.live(appState: appState).release(for: sender)
            appState.diagLog.info("Settings URI: route=release-section outcome=released")
        case .watchSpaces:
            SpaceReporter.shared.watch(sender: sender)
        case .unwatchSpaces:
            SpaceReporter.shared.unwatch(sender: sender)
        case let .watchNowPlaying(names):
            // The parser validated the names; the fields are the file's own.
            let fields = Set(names.compactMap(NowPlayingReport.Field.init(rawValue:)))
            if !NowPlayingReport.isOffered || fields.isEmpty || !NowPlayingReporter.shared.watch(sender: senderIdentity, fields: fields) {
                appState.diagLog.debug("Settings URI watch-now-playing: refused")
            }
        case .unwatchNowPlaying:
            NowPlayingReporter.shared.unwatch(sender: senderIdentity)
        default:
            break
        }
    }

    /// Makes holds end with whoever made them: a module that stops running, or any other approved app that
    /// quits, so a crash can't leave items or the hidden section stuck open. Quits are read from the running list:
    /// NSWorkspace posts no quit notice for an app with LSUIElement, which most menu bar apps are (#210).
    func installHoldReleases() {
        appState.moduleHost.onModuleQuit = { [weak self] in self?.releaseModuleHolds(for: $0) }
        guard Self.holderQuitWatcher == nil else { return }
        let watcher = RunningApplicationsWatcher { [weak self] _, quit in
            for holder in Self.quitHolders(quit) {
                self?.releaseHolds(ofTerminated: holder.bundle, pid: holder.pid)
            }
        }
        watcher.start()
        Self.holderQuitWatcher = watcher
    }

    /// Watches the running list for holders that quit; the app has one delegate, so one watch.
    private static var holderQuitWatcher: RunningApplicationsWatcher?

    /// The apps among the processes that quit, by bundle ID and process; a process without a bundle ID holds nothing.
    nonisolated static func quitHolders(_ quit: [RunningApplicationsWatcher.Process]) -> [(bundle: String, pid: pid_t)] {
        quit.compactMap { process in process.bundleIdentifier.map { ($0, process.pid) } }
    }

    /// An app quit. Its holds go unless another copy of it is still running, which may hold them too.
    func releaseHolds(ofTerminated bundle: String, pid: pid_t) {
        let running = Set(NSRunningApplication.runningApplications(withBundleIdentifier: bundle).filter { !$0.isTerminated }.map(\.processIdentifier))
        Self.releaseHolds(
            ofTerminated: (bundle, pid),
            running: running,
            items: heldItemReveals,
            section: HeldSectionReveals.live(appState: appState),
            spaces: SpaceReporter.shared,
            nowPlaying: NowPlayingReporter.shared
        )
    }

    /// Whether the process that quit was the last one of its app. NSWorkspace can still list it as the change
    /// arrives, so it is left out of the running ones.
    static func isLastProcess(_ pid: pid_t, among running: Set<pid_t>) -> Bool {
        running.subtracting([pid]).isEmpty
    }

    /// The whole of the termination path for a holder: its holds and Spaces watch go when its last
    /// process has quit. Its Now Playing watch is that process's own, so it goes **before** the last-process check: another
    /// copy of the app still running doesn't keep a dead process's fields in the union.
    static func releaseHolds(
        ofTerminated holder: (bundle: String, pid: pid_t),
        running: Set<pid_t>,
        items: HeldItemReveals,
        section: HeldSectionReveals,
        spaces: SpaceReporter,
        nowPlaying: NowPlayingReporter
    ) {
        nowPlaying.processExited(pid: holder.pid)
        guard isLastProcess(holder.pid, among: running) else { return }
        releaseHolds(for: holder.bundle, items: items, section: section, spaces: spaces, nowPlaying: nowPlaying)
    }

    /// A holder stopped running: everything it held goes.
    func releaseModuleHolds(for module: String) {
        Self.releaseHolds(
            for: module,
            items: heldItemReveals,
            section: HeldSectionReveals.live(appState: appState),
            spaces: SpaceReporter.shared,
            nowPlaying: NowPlayingReporter.shared
        )
    }

    /// Everything that ends with a holder, whether Rebrab launched it or not: its item holds, its hold on the
    /// hidden section, its Spaces reports and its Now Playing watches.
    static func releaseHolds(
        for holder: String,
        items: HeldItemReveals,
        section: HeldSectionReveals,
        spaces: SpaceReporter,
        nowPlaying: NowPlayingReporter
    ) {
        items.releaseAll(for: holder)
        section.releaseAll(for: holder)
        spaces.moduleQuit(bundleIdentifier: holder)
        nowPlaying.moduleQuit(bundleIdentifier: holder)
    }

    /// rebrab://reveal-item?bundle=X or ?item-id=Y reveals one item without its section.
    /// Reconceals with the Thaw Bar click path's menu-open-aware delay, unless
    /// hold=true asks to keep it shown until rebrab://release-item.
    private func handleRevealItemRequest(bundle: String?, itemID: String?, hold: Bool, sender: String) {
        let sectionController = appState.menuBarManager.sectionController
        guard sectionController.isOperational else {
            appState.diagLog.warning("Settings URI reveal-item: per-item reveal is unavailable on this OS")
            return
        }

        guard let identifier = SettingsURIHandler.resolveRevealItemIdentifier(
            bundle: bundle,
            itemID: itemID,
            sectionAssignment: sectionController.sectionAssignment
        ) else {
            appState.diagLog.warning("Settings URI reveal-item: missing or ambiguous bundle/item-id")
            return
        }

        if hold {
            heldItemReveals.hold(identifier, for: sender)
            appState.diagLog.info("Settings URI: route=reveal-item outcome=held")
            return
        }
        // A held reveal is automatic and the plan keeps it off a locked section; this one asks (MB-SEC-056).
        Task { [appState] in
            guard let admitted = await appState.menuBarManager.revealGate.admitItemPress(
                identifier,
                origin: .request,
                isConcealed: true
            ) else { return }
            // Zen Mode may have started since the link was let in: it reveals nothing then (MB-REV-016).
            guard !appState.menuBarManager.isZenModeActive else {
                if let minted = admitted.mintedItemGrantID {
                    appState.menuBarManager.revealGate.endItemGrant(SectionLayoutRecord.key(identifier), id: minted)
                }
                appState.diagLog.info("Settings URI reveal-item: not revealed, Zen Mode is on")
                return
            }
            let token = sectionController.beginTemporaryItemReveal(identifier, grantID: admitted.mintedItemGrantID)
            sectionController.scheduleTemporaryItemConceal(identifier, token: token)
            appState.diagLog.info("Settings URI: route=reveal-item outcome=revealed")
        }
    }

    /// rebrab://release-item?bundle=X or ?item-id=Y lets go of a hold; the item hides once nobody holds it.
    /// A bundle matches every held item of that app, since its items may have changed since the hold.
    private func handleReleaseItemRequest(bundle: String?, itemID: String?, sender: String) {
        let released = heldItemReveals.release(bundle: bundle, itemID: itemID, for: sender)
        guard !released.isEmpty else {
            appState.diagLog.warning("Settings URI release-item: missing, ambiguous or not held bundle/item-id")
            return
        }
        appState.diagLog.info("Settings URI: route=release-item outcome=released count=\(released.count)")
    }

    /// rebrab://reveal-section?section=hidden shows the hidden section; hold=true keeps it shown until
    /// rebrab://release-section.
    private func handleRevealSectionRequest(hold: Bool, sender: String) {
        guard hold else {
            // A module's reveal, Rebrab's own to the room (#132 round 1, item 4); still a request to the lock.
            appState.menuBarManager.revealAttribution.policy { appState.menuBarManager.section(withName: .hidden)?.show(origin: .request) }
            return
        }
        HeldSectionReveals.live(appState: appState).hold(for: sender)
        appState.diagLog.info("Settings URI: route=reveal-section outcome=held")
    }
}
