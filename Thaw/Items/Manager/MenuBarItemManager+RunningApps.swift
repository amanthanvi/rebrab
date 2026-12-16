//
//  MenuBarItemManager+RunningApps.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import AsyncAlgorithms
import Combine
import MenuBarModel
import ThawModuleKit

extension MenuBarItemManager {
    /// Apps starting and quitting, read from the running list rather than NSWorkspace's launch and quit notices: macOS
    /// posts those for no app with LSUIElement, which most menu bar apps are (#210). So a menu bar app's relaunch now
    /// settles the bar before a move pass, and its items leave the cache as it quits.
    ///
    /// Lifecycle: the watcher and both tasks live as long as `registered` holds them, and end together.
    ///
    /// - Parameter makeWatcher: Builds the watcher around its change handler; a test supplies one that reads its own list.
    /// - Returns: The watcher, started.
    @discardableResult
    func registerRunningApplicationEvents(
        into registered: inout Set<AnyCancellable>,
        makeWatcher: (@escaping @MainActor ([RunningApplicationsWatcher.Process], [RunningApplicationsWatcher.Process]) -> Void)
            -> RunningApplicationsWatcher = { RunningApplicationsWatcher(onChange: $0) }
    ) -> RunningApplicationsWatcher {
        let (launchEvents, launchContinuation) = AsyncStream<Void>.makeStream()
        let (quitEvents, quitContinuation) = AsyncStream<Void>.makeStream()
        let watcher = makeWatcher { [weak self] launched, quit in
            guard let self else { return }
            let changed = runningApplicationsChanged(launched: launched, quit: quit)
            if changed.launched { launchContinuation.yield() }
            if changed.quit { quitContinuation.yield() }
        }
        watcher.start()
        // A process that started or quit between the first read and the observation is caught here.
        watcher.refresh()
        registered.insert(AnyCancellable { watcher.stop() })

        // A new app may bring new items (an "unremembered" icon to restore, or one that moved section as its app
        // restarted), so the cache is read again once a burst of launches is over.
        let launchTask = Task { @MainActor [weak self] in
            for await _ in launchEvents.debounce(for: .seconds(1)) {
                guard self != nil else { return }
                MenuBarItemManager.diagLog.debug("Refreshing cache for potential new items after app launches")
                Task { [weak self] in
                    await self?.cacheItemsRegardless()
                    // Many apps register their NSStatusItem more than 1 s after they start, so the first pass sees no
                    // new window IDs. Checked again at +2.5 s and +5 s; cacheItemsIfNeeded bails when window IDs are
                    // unchanged, so this is cheap when the item showed up on the first pass.
                    try? await Task.sleep(for: .seconds(2.5))
                    await self?.cacheItemsIfNeeded()
                    try? await Task.sleep(for: .seconds(2.5))
                    await self?.cacheItemsIfNeeded()
                }
            }
        }
        registered.insert(AnyCancellable { launchTask.cancel() })

        // A full read, not cacheItemsIfNeeded: that is gated on the WindowServer menu bar window list, and an item
        // published only as an AXExtrasMenuBar child owns no window, so its app can quit without moving that list and
        // its row would outlive the owner. Due only when the quit purged something or the app is tracked.
        let quitTask = Task { @MainActor [weak self] in
            for await _ in quitEvents.debounce(for: .seconds(1)) {
                guard let self else { return }
                MenuBarItemManager.diagLog.debug("App terminated, refreshing cache")
                await cacheItemsRegardless()
            }
        }
        registered.insert(AnyCancellable { quitTask.cancel() })
        return watcher
    }

    /// What the processes that started and quit do at once, before the debounced cache reads: each start is noted
    /// (a tracked app's relaunch settles the bar), and each quit forgets the process's memoized icon and takes its
    /// items out of the cache, so a relaunch re-reads the icon and the layout editor's rows go with the app.
    ///
    /// A full read probes every app over Accessibility, so it is due only where an item may have come or gone: for a
    /// start, a tracked app or an app bundle that isn't background-only; for a quit, one whose items were purged or a
    /// tracked app. XPC services, extensions and helpers churn constantly, and the 3 s tick still sees anything they
    /// draw. MenuBarAgent is left out: its restart is MenuBarControlSession's, which re-asserts, lays out and then
    /// reads, in that order. A quit whose process ID also started in the same change is a reused ID; its items stay
    /// for the tick, which reads each item's process.
    ///
    /// - Parameter isAppProcess: Whether a running process is an app bundle that isn't background-only.
    /// - Returns: Whether a cache read is due for starts and for quits.
    @discardableResult
    func runningApplicationsChanged(
        launched: [RunningApplicationsWatcher.Process],
        quit: [RunningApplicationsWatcher.Process],
        isAppProcess: (pid_t) -> Bool = MenuBarItemManager.isAppProcess
    ) -> (launched: Bool, quit: Bool) {
        for process in quit {
            OverflowFallbackIcon.forgetIcon(forPID: process.pid)
        }
        let agent = SharedConstants.menuBarHostingBundleID
        let launched = launched.filter { $0.bundleIdentifier != agent }
        let started = Set(launched.map(\.pid))
        let quit = quit.filter { $0.bundleIdentifier != agent && !started.contains($0.pid) }
        for process in quit {
            recentQuits.recordQuit(pid: process.pid, bundleIdentifier: process.bundleIdentifier)
        }
        for process in launched {
            recentQuits.recordLaunch(pid: process.pid, bundleIdentifier: process.bundleIdentifier)
            noteAppLaunched(bundleID: process.bundleIdentifier)
        }
        var removedAny = false
        for process in quit {
            removedAny = purgeItems(ownedBy: process.pid, bundleIdentifier: process.bundleIdentifier) || removedAny
        }
        // The no-process copies of an app that quit, which no PID names (#282), by this change and the latest pass's read.
        let departed = NoProcessCopyPurge.departedBundles(
            quit: quit.map { (pid: $0.pid, bundleIdentifier: $0.bundleIdentifier) },
            launchedBundles: Set(launched.compactMap(\.bundleIdentifier)),
            latest: (rulesController as? RebrabSectionController)?.ownerlessInputs.running
        )
        removedAny = purgeNoProcessCopies(ofBundles: departed) || removedAny
        let trackedQuit = quit.contains { tracksItem(of: $0) }
        if trackedQuit {
            layoutPublication.invalidate()
        }
        return (
            launched.contains { tracksItem(of: $0) || isAppProcess($0.pid) },
            removedAny || trackedQuit
        )
    }

    /// Purge terminated owners from every section immediately so the layout editor need not wait for a debounced walk.
    /// Preserve saved section order to restore placement on relaunch.
    ///
    /// An item belongs to the process that drew it, `sourcePID ?? ownerPID`, as the tick's liveness check reads it: a hosted
    /// item goes with its app, not its host. The cache is written once, and only when something left, and the write
    /// invalidates the layout publication. Returns whether anything was removed.
    @discardableResult
    func purgeItems(ownedBy pid: pid_t, bundleIdentifier: String?) -> Bool {
        guard pid > 0 else { return false }
        var cache = itemCache
        var removed = 0
        for section in MenuBarSectionName.allCases {
            let before = cache[section].count
            cache[section].removeAll { ($0.sourcePID ?? $0.ownerPID) == pid }
            removed += before - cache[section].count
        }
        guard removed > 0 else { return false }
        itemCache = cache
        layoutPublication.invalidate()
        MenuBarItemManager.diagLog.info(
            "purgeItems: removed \(removed) item(s) of terminated app \(bundleIdentifier ?? "unnamed") (pid \(pid))"
        )
        return true
    }

    /// Takes the no-process copies of `bundles`' apps out of every section (`NoProcessCopyPurge`). The cache is written once, and
    /// only when something left, as `purgeItems` does. Returns whether anything was removed.
    @discardableResult
    func purgeNoProcessCopies(ofBundles bundles: Set<String>) -> Bool {
        let cache = NoProcessCopyPurge.removing(bundles: bundles, from: itemCache, keeping: withdrawnAppleItems)
        let removed = itemCache.managedItems.count - cache.managedItems.count
        guard removed > 0 else { return false }
        itemCache = cache
        layoutPublication.invalidate()
        MenuBarItemManager.diagLog.info("purgeNoProcessCopies: removed \(removed) no-process item(s) of \(bundles.count) quit app(s)")
        return true
    }

    /// An app bundle whose activation policy isn't `.prohibited`: a regular app or a menu bar app, not a helper.
    static nonisolated func isAppProcess(_ pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        return app.bundleURL?.pathExtension == "app" && app.activationPolicy != .prohibited
    }

    private func tracksItem(of process: RunningApplicationsWatcher.Process) -> Bool {
        process.bundleIdentifier.map { Self.tracksMenuBarItem(bundleID: $0, in: knownItemIdentifiers) } ?? false
    }
}
