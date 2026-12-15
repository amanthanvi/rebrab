//
//  ScanAcceptanceAndQuitLedgerTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw
import ThawModuleKit

/// Explicit scan-driven not-shown streaks (wringer 02#9), purge invalidation, and
/// `RecentQuitLedger` first-seen owner quit rejection (wringer 02#8, Carbon 7).
@MainActor
@Suite("Scan acceptance, not-shown streaks, and recent quit ledger", .serialized, .scratchDefaults)
struct ScanAcceptanceAndQuitLedgerTests {
    private typealias WatcherProcess = RunningApplicationsWatcher.Process

    private func makeItem(
        bundle: String,
        title: String = "Item",
        pid: pid_t,
        sourcePID: pid_t? = nil,
        width: CGFloat = 24
    ) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string(bundle), title: title, windowID: CGWindowID(max(1, Int(pid))), instanceIndex: 0),
            windowID: CGWindowID(max(1, Int(pid))),
            ownerPID: pid,
            sourcePID: sourcePID,
            bounds: CGRect(x: 900, y: 2, width: width, height: 24),
            title: title,
            isOnScreen: width > 0
        )
    }

    private func makeContext(visible: [MenuBarItem], hidden: [MenuBarItem] = []) -> MenuBarItemManager.CacheContext {
        let control = makeItem(bundle: "com.amanthanvi.rebrab-test", title: "HiddenControl", pid: 1, width: 10)
        var context = MenuBarItemManager.CacheContext(
            controlItems: MenuBarItemManager.ControlItemPair(hidden: control, alwaysHidden: nil),
            displayID: nil
        )
        // Every section set, as a real scan's rebucketing leaves it (retainingRunningOwners writes each one): the cache
        // compares its sections by key, so a scan equal to the published cache takes the unchanged path (M19a).
        for section in MenuBarSectionName.allCases {
            context.cache[section] = []
        }
        context.cache[.visible] = visible
        context.cache[.hidden] = hidden
        return context
    }

    // MARK: 02#9 Not-shown streaks (M19)

    @Test("Three equal fresh scans reach threshold while partial, cancelled, trust-spanning, and purge writes do not")
    func equalFreshScansReachThresholdWhilePartialCancelledTrustSpanAndPurgeDoNot() async {
        let manager = MenuBarItemManager()
        let unshown = makeItem(bundle: "com.example.unshown", title: "Ghost", pid: 401, width: 0)
        let other = makeItem(bundle: "com.example.other", title: "Other", pid: 402, width: 24)
        let running = RunningApplicationSnapshot(
            processIDs: [401, 402],
            bundleIdentifiers: ["com.example.unshown", "com.example.other"]
        )
        let context = makeContext(visible: [unshown, other])
        let freshIDs: Set = [unshown.uniqueIdentifier, other.uniqueIdentifier]

        // 1. Direct itemCache assignment and purgeItems NEVER increment notShownStreaks.
        manager.itemCache[.visible] = [unshown, other]
        #expect(manager.notShownStreaks[unshown.tag] == nil)
        #expect(manager.purgeItems(ownedBy: 402, bundleIdentifier: "com.example.other"))
        #expect(manager.notShownStreaks[unshown.tag] == nil)

        // Reset cache for equal-scan tests.
        let singleRunning = RunningApplicationSnapshot(processIDs: [401], bundleIdentifiers: ["com.example.unshown"])
        let singleContext = makeContext(visible: [unshown])
        let trustStart = AccessibilityTrustGeneration.current

        BarReadGate.$override.withValue(BarReadGate.Override(trusted: true)) {
            // 2. observationOnly (partial) scan never advances streak.
            let acceptedPartial = manager.acceptPreparedCacheScan(
                context: singleContext,
                running: singleRunning,
                publicationGeneration: manager.layoutPublication.generation,
                livenessQuitSeq: manager.recentQuits.sequence,
                trustAtStart: trustStart,
                freshIdentifiers: [unshown.uniqueIdentifier],
                observationOnly: true
            )
            #expect(acceptedPartial)
            #expect(manager.notShownStreaks[unshown.tag] == nil)

            // 3. Trust-spanning scan (trustAtStart != current OR trusted == false) never advances streak.
            _ = manager.acceptPreparedCacheScan(
                context: singleContext,
                running: singleRunning,
                publicationGeneration: manager.layoutPublication.generation,
                livenessQuitSeq: manager.recentQuits.sequence,
                trustAtStart: trustStart &+ 99,
                freshIdentifiers: [unshown.uniqueIdentifier],
                observationOnly: false
            )
            #expect(manager.notShownStreaks[unshown.tag] == nil)

            // 4. First accepted fresh scan (even with unchangedCacheOwesDeferredWork == true) increments AT MOST ONCE.
            manager.publishedCacheAwaitsFullScan = true
            let scan1 = manager.acceptPreparedCacheScan(
                context: singleContext,
                running: singleRunning,
                publicationGeneration: manager.layoutPublication.generation,
                livenessQuitSeq: manager.recentQuits.sequence,
                trustAtStart: trustStart,
                freshIdentifiers: [unshown.uniqueIdentifier],
                observationOnly: false
            )
            #expect(scan1)
            #expect(manager.notShownStreaks[unshown.tag] == 1, "deferred work path must increment at most once")
            #expect(manager.itemsNotShownOnBarTags.isEmpty)

            // 5. Second and third identical accepted fresh scans reach threshold 3 and publish tag, on the unchanged path:
            // a republish would run finishPublishedCache, which clears a restoring-order flag stuck for over 10 s.
            manager.isRestoringItemOrder = true
            manager.isRestoringItemOrderTimestamp = .now - .seconds(11)
            defer {
                manager.isRestoringItemOrder = false
                manager.isRestoringItemOrderTimestamp = nil
            }
            for expectedStreak in 2 ... 3 {
                _ = manager.acceptPreparedCacheScan(
                    context: singleContext,
                    running: singleRunning,
                    publicationGeneration: manager.layoutPublication.generation,
                    livenessQuitSeq: manager.recentQuits.sequence,
                    trustAtStart: trustStart,
                    freshIdentifiers: [unshown.uniqueIdentifier],
                    observationOnly: false
                )
                #expect(manager.notShownStreaks[unshown.tag] == expectedStreak)
                #expect(manager.isRestoringItemOrder, "scan \(expectedStreak) didn't republish the equal cache")
            }
            #expect(manager.itemsNotShownOnBarTags.contains(unshown.tag))
        }

        // 6. Cancelled task never accepts scan or advances streak.
        let cancelledTask = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return manager.canAcceptCacheScan(
                candidates: [unshown],
                publicationGeneration: manager.layoutPublication.generation,
                livenessQuitSeq: manager.recentQuits.sequence
            )
        }
        #expect(!(await cancelledTask.value))
        _ = (context, freshIDs, running)
    }

    // MARK: 02#8 Purge & tracked-quit invalidation (M20)

    @Test("Every purge path and tracked-but-no-tile quit invalidates an in-flight cache scan")
    func everyPurgeAndTrackedNoTileQuitInvalidatesInFlightScan() {
        let manager = MenuBarItemManager()

        // 1. purgeItems invalidates layoutPublication.
        let item1 = makeItem(bundle: "com.example.one", pid: 501)
        manager.itemCache[.visible] = [item1]
        let gen1 = manager.layoutPublication.generation
        #expect(manager.purgeItems(ownedBy: 501, bundleIdentifier: "com.example.one"))
        #expect(!manager.layoutPublication.canPublish(generation: gen1))

        // 2. purgeNoProcessCopies invalidates layoutPublication.
        let ownerless = makeItem(bundle: "com.example.two", pid: 0, sourcePID: nil)
        manager.itemCache[.hidden] = [ownerless]
        let gen2 = manager.layoutPublication.generation
        #expect(manager.purgeNoProcessCopies(ofBundles: ["com.example.two"]))
        #expect(!manager.layoutPublication.canPublish(generation: gen2))

        // 3. purgeDepartedOwners invalidates layoutPublication.
        let item3 = makeItem(bundle: "com.example.three", pid: 503)
        manager.itemCache[.visible] = [item3]
        let gen3 = manager.layoutPublication.generation
        manager.purgeDepartedOwners(processIDs: [], bundleIdentifiers: [])
        #expect(!manager.layoutPublication.canPublish(generation: gen3))

        // 4. Tracked-but-no-tile quit invalidates layoutPublication even when itemCache holds no tile.
        manager.knownItemIdentifiers.insert("com.example.tracked:Item")
        let gen4 = manager.layoutPublication.generation
        _ = manager.runningApplicationsChanged(
            launched: [],
            quit: [WatcherProcess(pid: 504, bundleIdentifier: "com.example.tracked")],
            isAppProcess: { _ in false }
        )
        #expect(!manager.layoutPublication.canPublish(generation: gen4))
    }

    // MARK: 02#8 First-seen quit ledger, PID vs bundle launch, ring overflow, discarded pass (M20, Carbon 7)

    @Test("First-seen untracked quit rejects stale scan while unrelated helper quit allows it; ring overflow and PID-vs-bundle launches behave strictly")
    func firstSeenUntrackedOwnerQuittingMidScanNotPublishedWhileUnrelatedHelperQuitAllowed() async {
        let manager = MenuBarItemManager()
        let newcomer = makeItem(bundle: "com.example.firstseen", title: "New", pid: 601)
        let context = makeContext(visible: [newcomer])
        let running = RunningApplicationSnapshot(processIDs: [601], bundleIdentifiers: ["com.example.firstseen"])
        let trustStart = AccessibilityTrustGeneration.current

        // 1. Unrelated helper quitting mid-scan does NOT discard scan.
        let seqBeforeHelper = manager.recentQuits.sequence
        let genBeforeHelper = manager.layoutPublication.generation
        _ = manager.runningApplicationsChanged(
            launched: [],
            quit: [WatcherProcess(pid: 9999, bundleIdentifier: "com.apple.unrelated.helper")],
            isAppProcess: { _ in false }
        )
        #expect(
            manager.canAcceptCacheScan(
                candidates: context.cache.managedItems,
                publicationGeneration: genBeforeHelper,
                livenessQuitSeq: seqBeforeHelper
            )
        )

        // 2. First-seen untracked app (not in itemCache or knownItemIdentifiers) quits mid-scan -> rejected!
        let seqBeforeQuit = manager.recentQuits.sequence
        let genBeforeQuit = manager.layoutPublication.generation
        _ = manager.runningApplicationsChanged(
            launched: [],
            quit: [WatcherProcess(pid: 601, bundleIdentifier: "com.example.firstseen")],
            isAppProcess: { _ in false }
        )
        var pass = BarReadRecord.Pass()
        pass.read = BarReadRecord.Read(hasFreshKnownInventory: true)
        let accepted = await manager.runCacheCommitPass(into: &pass) {
            manager.acceptPreparedCacheScan(
                context: context,
                running: running,
                publicationGeneration: genBeforeQuit,
                livenessQuitSeq: seqBeforeQuit,
                trustAtStart: trustStart,
                freshIdentifiers: [newcomer.uniqueIdentifier],
                observationOnly: false
            )
        }
        #expect(!accepted, "first-seen owner quitting mid-scan must not be published")
        #expect(pass.read == nil, "discarded pass must clear thisRead.read so lastRead is not advanced")
        #expect(manager.itemCache[.visible].isEmpty)

        // 3. Simultaneous launch + quit on reused PID keeps candidate allowed (reused-PID policy preserved).
        let seqBeforeReuse = manager.recentQuits.sequence
        let genBeforeReuse = manager.layoutPublication.generation
        _ = manager.runningApplicationsChanged(
            launched: [WatcherProcess(pid: 602, bundleIdentifier: "com.example.reused")],
            quit: [WatcherProcess(pid: 602, bundleIdentifier: "com.example.old")],
            isAppProcess: { _ in false }
        )
        let reusedItem = makeItem(bundle: "com.example.reused", pid: 602)
        #expect(
            manager.canAcceptCacheScan(
                candidates: [reusedItem],
                publicationGeneration: genBeforeReuse,
                livenessQuitSeq: seqBeforeReuse
            )
        )

        // 4. Carbon 7: new-PID launch of same bundle must NOT clear earlier quit of OLD PID for PID-bearing candidate,
        //    while bundle launch DOES clear earlier quit for ownerless (PID == 0) candidate.
        var ledger = RecentQuitLedger(capacity: 8)
        let base = ledger.sequence
        ledger.recordQuit(pid: 700, bundleIdentifier: "com.example.relaunch")
        ledger.recordLaunch(pid: 701, bundleIdentifier: "com.example.relaunch")
        let oldPIDItem = makeItem(bundle: "com.example.relaunch", pid: 700)
        let ownerlessItem = makeItem(bundle: "com.example.relaunch", pid: 0, sourcePID: nil)
        #expect(ledger.hasDepartedCandidate(among: [oldPIDItem], since: base), "new PID launch must not clear old PID quit")
        #expect(!ledger.hasDepartedCandidate(among: [ownerlessItem], since: base), "bundle relaunch supersedes ownerless quit")

        // 5. Carbon 7: ring overflow fails closed when events after baseSequence were evicted.
        var smallLedger = RecentQuitLedger(capacity: 3)
        let overflowBase = smallLedger.sequence
        for offset in 1 ... 5 {
            smallLedger.recordQuit(pid: pid_t(8000 + offset), bundleIdentifier: "com.example.helper.\(offset)")
        }
        let innocent = makeItem(bundle: "com.example.innocent", pid: 9001)
        #expect(smallLedger.hasDepartedCandidate(among: [innocent], since: overflowBase), "ring overflow must fail closed")
    }
}
