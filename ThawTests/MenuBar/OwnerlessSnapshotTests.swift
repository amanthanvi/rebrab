//
//  OwnerlessSnapshotTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

// MARK: - Doubles

@MainActor
private final class Hider: SectionHiding {
    var unavailableReason: String?
    var isPerApp = false
    var perAppHidden: Set<String> = []
    var perAppUntracked: Set<String> = []
    var perAppChangedExternally: Set<String> = []
    private(set) var presented: [Set<String>] = []
    func userWantsHidden(_: Set<String>) { /* Not asked here. */ }
    func apply(_ plan: HidingPlan, presenting: Set<String>) async -> HidingApplyOutcome {
        presented.append(presenting)
        return .applied(plan)
    }
}

@MainActor
private final class Context: SectionControlContext {
    var liveItems: [MenuBarItem] = []
    var savedSectionOrder: [String: [String]] = [:]
    var tempShowInterval: TimeInterval = 1
    func isMenuOpen(forItem _: String) async -> Bool {
        false
    }

    func hidingDidChange() { /* Nothing follows. */ }
    func revealWillStart(alreadyRevealed _: Bool) { /* Nothing follows. */ }
    func restoreOrder(revealing _: MenuBarSectionName) async { /* Nothing follows. */ }
    func orderDidCommit() { /* Nothing follows. */ }
}

/// One row of the ownerless rule: the snapshot's process, the app's running processes and whether it's concealed.
nonisolated private struct Row: CustomTestStringConvertible, Sendable {
    let name: String
    let snapshotPID: pid_t
    let running: [pid_t]
    let concealed: Bool
    let makesOne: Bool
    var testDescription: String {
        name
    }
}

// MARK: - The rule

/// #231, Option 2: the item of an app that relaunched while Standard's assertion leaves it out stays listed, from its
/// retained snapshot with no process, and a press or a trigger's hold reaches the one running copy.
///
/// A refused press records the item in the failure ledger, which `MenuBarItemManager` keeps in `Defaults`, so the suite
/// writes it to a scratch store: on CI those writes landed in another test's (`SpaceAppearanceEditingTests`).
@MainActor
@Suite("An ownerless snapshot for a concealed relaunch", .scratchDefaults)
struct OwnerlessSnapshotTests {
    private nonisolated static let bundle = "com.example.gate"
    private nonisolated static let oldPID: pid_t = 4100
    private nonisolated static let newPID: pid_t = 4200
    private let suites = ScratchSuites(prefix: "OwnerlessSnapshot")

    private static func snapshot(pid: pid_t = oldPID, bundle: String = bundle) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string(bundle), title: "GE1", instanceIndex: 0),
            windowID: 7,
            ownerPID: pid,
            sourcePID: pid,
            bounds: CGRect(x: 50, y: 0, width: 24, height: 24),
            title: "GE1",
            isOnScreen: true
        )
    }

    private static var key: String {
        snapshot().canonicalIdentifier
    }

    private nonisolated static let rows: [Row] = [
        Row(name: "a concealed app relaunched, one copy", snapshotPID: oldPID, running: [newPID], concealed: true, makesOne: true),
        Row(name: "the snapshot's own process still runs", snapshotPID: oldPID, running: [oldPID], concealed: true, makesOne: false),
        Row(name: "the app isn't concealed", snapshotPID: oldPID, running: [newPID], concealed: false, makesOne: false),
        Row(name: "the app doesn't run", snapshotPID: oldPID, running: [], concealed: true, makesOne: false),
        Row(name: "two copies run", snapshotPID: oldPID, running: [newPID, newPID + 1], concealed: true, makesOne: false),
        Row(name: "two copies, one the snapshot's", snapshotPID: oldPID, running: [oldPID, newPID], concealed: true, makesOne: false),
    ]

    @Test("Only a concealed app with one running copy that isn't the snapshot's own process gets one", arguments: rows)
    fileprivate func rule(_ row: Row) throws {
        let concealed: Set<String> = row.concealed ? [Self.bundle] : []
        let made = RebrabSectionController.ownerless(for: Self.snapshot(pid: row.snapshotPID), runningPIDs: row.running, concealed: concealed)
        #expect((made != nil) == row.makesOne)
        guard let made else { return }
        #expect(RebrabSectionController.isOwnerless(made))
        #expect(made.tag == Self.snapshot().tag, "the same identity, so its section, order and picture follow it")
        #expect(made.bounds == Self.snapshot().bounds && made.title == "GE1")
    }

    @Test("An item with no bundle namespace never gets one")
    func noBundle() {
        let item = MenuBarItem(
            tag: MenuBarItemTag(namespace: .null, title: "X", instanceIndex: 0),
            windowID: 9, ownerPID: Self.oldPID, sourcePID: Self.oldPID, bounds: .zero, title: "X", isOnScreen: true
        )
        #expect(RebrabSectionController.ownerless(for: item, runningPIDs: [Self.newPID], concealed: [Self.bundle]) == nil)
    }

    @Test("A walked item is never ownerless: it names its process")
    func walkedItemsNameAProcess() {
        #expect(!RebrabSectionController.isOwnerless(Self.snapshot()))
        let ownerOnly = MenuBarItem(
            tag: Self.snapshot().tag, windowID: 7, ownerPID: 0, sourcePID: Self.newPID, bounds: .zero, title: "GE1", isOnScreen: true
        )
        #expect(!RebrabSectionController.isOwnerless(ownerOnly))
    }

    // MARK: Publication

    /// GE1's app running as each of pids.
    private nonisolated static func gate(_ pids: [pid_t]) -> [RunningApplicationSnapshot.App] {
        pids.map { .init(pid: $0, bundleIdentifier: bundle, localizedName: "Gate") }
    }

    /// A controller whose saved layout puts GE1 in Hidden and whose retained store holds its snapshot, written before the
    /// controller starts, as a launch finds them. The Mac it reads says GE1's app is concealed and runs once, as newPID,
    /// with others besides when given.
    private func controller(
        retained: MenuBarItem = snapshot(),
        concealed: Set<String> = [bundle],
        running: [pid_t] = [newPID],
        others: [RunningApplicationSnapshot.App] = []
    ) throws -> (RebrabSectionController, Hider, Context, UserDefaults) {
        let defaults = try #require(suites.make())
        SectionLayoutRecord(savedOrder: ["hidden": [Self.key]]).save(to: defaults)
        RetainedSnapshots.save([Self.key: retained], to: defaults)
        let hider = Hider(), context = Context()
        let controller = RebrabSectionController(context: context, hider: hider, defaults: defaults, ownBundleIDs: [])
        controller.ownerlessInputs.concealed = { concealed }
        controller.noteRunning(.make(Self.gate(running) + others))
        return (controller, hider, context, defaults)
    }

    private func published(_ controller: RebrabSectionController, walked: [MenuBarItem] = []) -> MenuBarItemCache {
        var cache = MenuBarItemCache(displayID: 1)
        cache[.visible] = walked
        return RebrabMenuBarBackend().rebucket(cache, hider: controller, allowsAlwaysHidden: true)
    }

    @Test("The login case: a snapshot an earlier run saved, of an app launched once the assertion is up, is listed")
    func loginCase() throws {
        let (controller, _, _, _) = try controller()
        let snapshot = try #require(controller.snapshot(for: Self.key))
        #expect(RebrabSectionController.isOwnerless(snapshot))
        let cache = published(controller)
        #expect(cache[.hidden].map(\.canonicalIdentifier) == [Self.key])
        let live = cache.retainingRunningOwners(processIDs: [Self.newPID], bundleIdentifiers: [Self.bundle])
        #expect(live[.hidden].map(\.canonicalIdentifier) == [Self.key], "kept while its app runs")
        let quit = cache.retainingRunningOwners(processIDs: [], bundleIdentifiers: [])
        #expect(quit[.hidden].isEmpty, "dropped once its app quits")
    }

    @Test("Without the rule, as before #231, the relaunch's old snapshot is dropped at publication")
    func withoutTheRuleItIsDropped() throws {
        let (controller, _, _, _) = try controller(concealed: [])
        let cache = published(controller)
        #expect(cache[.hidden].map(\.ownerPID) == [Self.oldPID])
        #expect(cache.retainingRunningOwners(processIDs: [Self.newPID], bundleIdentifiers: [Self.bundle])[.hidden].isEmpty)
    }

    @Test("A key the walk lists is published from the walk, with its process, and no ownerless copy beside it")
    func walkedKeyWins() throws {
        let (controller, _, _, _) = try controller()
        let cache = published(controller, walked: [Self.snapshot(pid: Self.newPID)])
        #expect(cache[.hidden].map(\.ownerPID) == [Self.newPID])
    }

    @Test("The ownerless copy is never retained: the store and the controller keep the snapshot it was made from")
    func neverRetained() async throws {
        let (controller, _, context, defaults) = try controller()
        context.liveItems = published(controller).managedItems
        #expect(context.liveItems.contains(where: RebrabSectionController.isOwnerless))
        await controller.applyNow()
        #expect(controller.retained[Self.key]?.ownerPID == Self.oldPID)
        #expect(RetainedSnapshots.load(from: defaults)[Self.key]?.ownerPID == Self.oldPID)
    }

    // MARK: A press and a trigger

    @Test("A press resolves the one running copy, and stays unresolved with two")
    func pressResolves() throws {
        let made = try #require(RebrabSectionController.ownerless(for: Self.snapshot(), runningPIDs: [Self.newPID], concealed: [Self.bundle]))
        let resolved = ItemOwnerLookup.resolving(made) { _ in [Self.newPID] }
        #expect(resolved.sourcePID == Self.newPID && resolved.ownerPID == Self.newPID)
        #expect(ItemOwnerLookup.resolving(made) { _ in [Self.newPID, Self.newPID + 1] }.ownerPID == 0)
    }

    @Test("A trigger finds it by its app, holds it by its ID, and the hold presents its app")
    func triggerHold() async throws {
        let (controller, hider, _, _) = try controller()
        let listed = SettingsURIHandler.launcherItems(from: published(controller).managedItems) { _ in .hidden }
        let item = try #require(listed.first { $0.bundleId == Self.bundle }, "a trigger's showApp looks items up by bundleId")
        let identifier = try #require(SettingsURIHandler.resolveRevealItemIdentifier(
            bundle: nil, itemID: item.id, sectionAssignment: controller.sectionAssignment
        ))
        #expect(identifier == Self.key)
        let holds = HeldItemReveals(reveal: controller.revealItemTemporarily, conceal: controller.concealTemporarilyRevealedItem)
        holds.hold(identifier, for: "trigger")
        await controller.applyNow()
        #expect(controller.presentingBundleIDs == [Self.bundle])
        #expect(hider.presented.last == [Self.bundle])
    }

    // MARK: #262 round 1

    /// Records what a concealed click refused and pressed.
    @MainActor
    private final class PressLog {
        var refusals: [String] = []
        var presses = 0
    }

    /// One click on item through `clickConcealedItem`, with the app's running processes scripted and every press recorded.
    private func click(_ item: MenuBarItem, running: [pid_t]) async -> PressLog {
        let log = PressLog()
        let manager = MenuBarItemManager(barSettling: BarSettling())
        await ConcealedPress.$runningPIDs.withValue({ _ in running }) {
            await ConcealedPress.$refused.withValue({ log.refusals.append($0) }) {
                await ConcealedPress.$own.withValue({ _ in log.presses += 1; return true }) {
                    await ConcealedPress.$hosted.withValue({ _ in log.presses += 1; return true }) {
                        _ = await manager.clickConcealedItem(item: item, with: .left, on: CGMainDisplayID())
                    }
                }
            }
        }
        return log
    }

    @Test("A press on an ownerless snapshot whose app has quit, or runs twice, is refused before anything is pressed")
    func unresolvedPressIsRefused() async throws {
        let made = try #require(RebrabSectionController.ownerless(for: Self.snapshot(), runningPIDs: [Self.newPID], concealed: [Self.bundle]))
        for running in [[], [Self.newPID, Self.newPID + 1]] as [[pid_t]] {
            let log = await click(made, running: running)
            #expect(log.refusals == ["unresolved"], "\(running.count) running")
            #expect(log.presses == 0)
        }
        #expect(await click(made, running: [Self.newPID]).refusals.isEmpty, "one copy resolves, so it isn't refused here")
    }

    @Test("After the present, a press aims at the item its relaunched app lists under the same key, or at nothing")
    func pressAimsAtTheExactItem() async throws {
        let made = try #require(RebrabSectionController.ownerless(for: Self.snapshot(), runningPIDs: [Self.newPID], concealed: [Self.bundle]))
        let resolved = ItemOwnerLookup.resolving(made) { _ in [Self.newPID] }
        // The relaunch put a sibling where GE1 was, and GE1 to its right.
        let sibling = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string(Self.bundle), title: "GE2", instanceIndex: 0),
            windowID: 8, ownerPID: Self.newPID, sourcePID: Self.newPID, bounds: Self.snapshot().bounds, title: "GE2", isOnScreen: true
        )
        let moved = MenuBarItem(
            tag: Self.snapshot().tag, windowID: 9, ownerPID: Self.newPID, sourcePID: Self.newPID,
            bounds: CGRect(x: 80, y: 0, width: 24, height: 24), title: "GE1", isOnScreen: true
        )
        let manager = MenuBarItemManager(barSettling: BarSettling())
        func target(_ fresh: [MenuBarItem]?, wasOwnerless: Bool = true) async -> MenuBarItem? {
            await ConcealedPress.$freshRead.withValue({ _ in fresh }) {
                await manager.exactPressTarget(for: resolved, wasOwnerless: wasOwnerless)
            }
        }
        #expect(await target([sibling, moved]) == moved, "the same key, at its new place")
        #expect(await target([sibling]) == nil, "never the sibling at the old frame")
        #expect(await target(nil) == nil, "an app that didn't answer")
        #expect(await target([sibling], wasOwnerless: false) == resolved, "a live item is pressed as before")
    }

    @Test("A partial walk doesn't carry an ownerless snapshot over as walked")
    func partialWalkDropsIt() throws {
        let made = try #require(RebrabSectionController.ownerless(for: Self.snapshot(), runningPIDs: [Self.newPID], concealed: [Self.bundle]))
        let live = Self.snapshot(pid: 5000, bundle: "com.example.other")
        let merged = MenuBarItemCache.mergingLiveCachedItems(
            snapshotItems: [], previousCachedItems: [made, live], processIDs: [5000, Self.newPID], bundleIdentifiers: [Self.bundle, "com.example.other"]
        )
        #expect(merged == [live])
    }

    @Test("The count is taken from the published cache, by section")
    func countIsTakenAtPublication() throws {
        let made = try #require(RebrabSectionController.ownerless(for: Self.snapshot(), runningPIDs: [Self.newPID], concealed: [Self.bundle]))
        var cache = MenuBarItemCache(displayID: 1)
        cache[.hidden] = [made, Self.snapshot(pid: 5000, bundle: "com.example.other")]
        cache[.alwaysHidden] = [made]
        #expect(OwnerlessLog.counts(in: cache) == [.hidden: 1, .alwaysHidden: 1])
        #expect(OwnerlessLog.counts(in: MenuBarItemCache(displayID: 1)).isEmpty)

        cache[.alwaysHidden] = []
        MenuBarItemManager(barSettling: BarSettling()).publishItemCache(cache)
        #expect(OwnerlessLog.last == [.hidden: 1], "publication logged it")
    }

    @Test("A relaunch's old process, terminated but still listed, isn't a second copy")
    func terminatedProcessesDontCount() {
        #expect(ItemOwnerLookup.livePIDs([(pid: 4100, isTerminated: true), (pid: 4200, isTerminated: false)]) == [4200])
    }

    @Test("The ownerless copy dates its retained entry as a live concealed snapshot does, so it isn't pruned while its app runs")
    func datesItsEntryAsTheLiveSnapshotDoes() async throws {
        let date = Date(timeIntervalSince1970: 2_000_000_000)
        for retained in [Self.snapshot(), Self.snapshot(pid: Self.newPID)] {
            let (controller, _, context, defaults) = try controller(retained: retained)
            controller.pruneInputs.now = { date }
            context.liveItems = published(controller).managedItems
            #expect(context.liveItems.map(\.canonicalIdentifier) == [Self.key])
            await controller.applyNow()
            #expect(RetainedSnapshotPrune.load(from: defaults)[Self.key] == date, "PID \(retained.ownerPID)")
        }
    }

    @Test("A settle counts no ownerless snapshot as a process still to resolve")
    func settleDoesntWaitOnTheirProcess() throws {
        let made = try #require(RebrabSectionController.ownerless(for: Self.snapshot(), runningPIDs: [Self.newPID], concealed: [Self.bundle]))
        #expect(SettlingSourcePIDs.unresolvedCount(in: [made, made]) == 0)
    }

    // MARK: Settling

    @Test("A settle doesn't count an ownerless item's app as back on the bar")
    func settleSkipsIt() throws {
        let made = try #require(RebrabSectionController.ownerless(for: Self.snapshot(), runningPIDs: [Self.newPID], concealed: [Self.bundle]))
        let other = Self.snapshot(pid: 5000, bundle: "com.example.other")
        #expect(MenuBarItemManager.reattachedBundleIDs(in: [made, other]) == ["com.example.other"])
    }

    // MARK: #262's live check: the snapshot is taken at publication

    /// What the Mac reads as B's sequence goes on: GateE's running processes and whether it's concealed.
    @MainActor
    private final class Mac {
        var running: [pid_t] = [OwnerlessSnapshotTests.oldPID]
        var concealed: Set<String> = []
    }

    @Test("B's live sequence: assigned Hidden before launch with no snapshot, walked once, concealed, quit, relaunched: the ownerless copy is published")
    func liveSequence() async throws {
        let defaults = try #require(suites.make())
        // The kit's record (`rec.py`): GE1 assigned Hidden and ordered there, written before launch, with no snapshot.
        let record = #"{"assignment":{"com.example.gate:GE1":"hidden"},"order":["hidden",["com.example.gate:GE1"]]}"#
        defaults.set(Data(record.utf8), forKey: SectionLayoutRecord.defaultsKey)
        let hider = Hider(), context = Context(), mac = Mac()
        let controller = RebrabSectionController(context: context, hider: hider, defaults: defaults, ownBundleIDs: [])
        controller.ownerlessInputs.concealed = { mac.concealed }
        controller.listing.read = { _ in nil }
        #expect(controller.sectionAssignment[Self.key] == .hidden)
        let manager = MenuBarItemManager(barSettling: BarSettling())
        /// One publication, as `cacheItemsRegardless` makes it: the pass's read of the running apps, then rebucketed and the
        /// liveness filter by that read (`rebucketedLive`), then published.
        func publish(walked: [MenuBarItem]) -> MenuBarItemCache {
            var walk = MenuBarItemCache(displayID: 1)
            walk[.visible] = walked
            let cache = walk.rebucketedLive(
                backend: RebrabMenuBarBackend(), hider: controller, allowsAlwaysHidden: true, running: .make(Self.gate(mac.running))
            )
            RulesController.$override.withValue(.init(controller: controller)) { manager.publishItemCache(cache) }
            return cache
        }

        // The launch's application runs before the first walk: it hides GateE and retains nothing.
        await controller.applyNow()
        #expect(controller.retained.isEmpty, "nothing listed yet")

        // The first walk lists GE1, still drawn: the publication retains it.
        _ = publish(walked: [Self.snapshot()])
        #expect(controller.retained[Self.key]?.ownerPID == Self.oldPID, "retained at publication")
        #expect(RetainedSnapshots.load(from: defaults)[Self.key]?.ownerPID == Self.oldPID, "and saved")

        // Concealed: no walk lists it, and its snapshot is published with its running process.
        mac.concealed = [Self.bundle]
        #expect(publish(walked: [])[.hidden].map(\.ownerPID) == [Self.oldPID])

        // Quit, by its PID: the liveness filter drops it, as the purge does, and the snapshot stays retained.
        mac.running = []
        #expect(publish(walked: [])[.hidden].isEmpty)
        #expect(controller.retained[Self.key]?.ownerPID == Self.oldPID)

        // Relaunched while concealed: the ownerless copy is published and counted, and the store keeps the snapshot.
        mac.running = [Self.newPID]
        let relaunched = publish(walked: [])
        #expect(relaunched[.hidden].map(RebrabSectionController.isOwnerless) == [true])
        #expect(OwnerlessLog.last == [.hidden: 1])
        #expect(controller.retained[Self.key]?.ownerPID == Self.oldPID)
        #expect(RetainedSnapshots.load(from: defaults)[Self.key]?.ownerPID == Self.oldPID)
    }

    @Test("A publication fills only the gap: a retained item whose title changes saves nothing, until the next application")
    func publicationDoesntRefresh() async throws {
        let (controller, _, context, defaults) = try controller(retained: Self.snapshot(pid: Self.newPID))
        controller.listing.read = { _ in nil }
        let retitled = MenuBarItem(
            tag: Self.snapshot().tag, windowID: 7, ownerPID: Self.newPID, sourcePID: Self.newPID,
            bounds: Self.snapshot().bounds, title: "GE1 12:01", isOnScreen: true
        )
        let cache = published(controller, walked: [retitled])
        #expect(cache[.hidden].map(\.title) == ["GE1 12:01"], "the walk lists the new title")
        RulesController.$override.withValue(.init(controller: controller)) {
            MenuBarItemManager(barSettling: BarSettling()).publishItemCache(cache)
        }
        #expect(controller.retained[Self.key]?.title == "GE1", "the snapshot stays the old one")
        #expect(RetainedSnapshots.load(from: defaults)[Self.key]?.title == "GE1", "and nothing is saved")

        context.liveItems = cache.managedItems
        await controller.applyNow()
        #expect(controller.retained[Self.key]?.title == "GE1 12:01", "the next application refreshes it")
        #expect(RetainedSnapshots.load(from: defaults)[Self.key]?.title == "GE1 12:01")
    }

    // MARK: #263, a PID another app now has

    private nonisolated static let otherApp = RunningApplicationSnapshot.App(pid: oldPID, bundleIdentifier: "com.example.other", localizedName: "Other")

    @Test("A snapshot whose PID another app now has, its own app not running: published with no process, then dropped")
    func reusedPIDAppNotRunning() throws {
        let (controller, _, _, _) = try controller(concealed: [], running: [], others: [Self.otherApp])
        let cache = published(controller)
        #expect(cache[.hidden].map(RebrabSectionController.isOwnerless) == [true], "the reused PID isn't its process")
        let live = cache.retainingRunningOwners(processIDs: [Self.oldPID], bundleIdentifiers: ["com.example.other"])
        #expect(live[.hidden].isEmpty, "the reused PID no longer keeps it")
    }

    @Test("A snapshot whose PID another app now has, its app running and shown: kept only while its app runs")
    func reusedPIDAppRunning() throws {
        let (controller, _, _, _) = try controller(concealed: [], others: [Self.otherApp])
        let cache = published(controller)
        #expect(cache[.hidden].map(RebrabSectionController.isOwnerless) == [true])
        #expect(cache.retainingRunningOwners(processIDs: [Self.oldPID, Self.newPID], bundleIdentifiers: [Self.bundle])[.hidden].count == 1)
        #expect(cache.retainingRunningOwners(processIDs: [Self.oldPID], bundleIdentifiers: ["com.example.other"])[.hidden].isEmpty)
        // A press never aims at the reused PID: it resolves the app's one running process, or a click refuses it.
        let published = try #require(cache[.hidden].first)
        #expect(ItemOwnerLookup.resolving(published) { _ in [Self.newPID] }.sourcePID == Self.newPID)
        #expect(RebrabSectionController.isOwnerless(ItemOwnerLookup.resolving(published) { _ in [Self.newPID, Self.newPID + 1] }))
    }

    /// A #262 guard more than #263 evidence: the ownerless copy came before this change too, since condition 1 holds.
    @Test("A snapshot whose PID another app now has, its app concealed and running once: the ownerless copy")
    func reusedPIDConcealed() throws {
        let (controller, _, _, _) = try controller(others: [Self.otherApp])
        let snapshot = try #require(controller.snapshot(for: Self.key))
        #expect(RebrabSectionController.isOwnerless(snapshot))
        #expect(snapshot.tag == Self.snapshot().tag)
    }

    @Test("A snapshot whose process runs as its own app is published as it is, concealed or not")
    func matchingPIDIsUnchanged() throws {
        for concealed in [[], [Self.bundle]] as [Set<String>] {
            let (controller, _, _, _) = try controller(retained: Self.snapshot(pid: Self.newPID), concealed: concealed)
            #expect(controller.snapshot(for: Self.key) == Self.snapshot(pid: Self.newPID), "concealed: \(!concealed.isEmpty)")
        }
    }

    @Test("A PID with no running app, or whose app has quit, is gone: published as it is, so the liveness check drops it")
    func goneIsAsToday() throws {
        let quit = RunningApplicationSnapshot.make([.init(pid: Self.oldPID, bundleIdentifier: Self.bundle, localizedName: nil, isTerminated: true)])
        #expect(quit.processIDs.isEmpty && quit.namespacesByPID.isEmpty, "a quit app is no process")
        let reads = RunningApplicationSnapshot.make(Self.gate([Self.newPID]))
        #expect(!reads.isProcess(Self.oldPID, of: .string(Self.bundle)) && !reads.isReused(Self.oldPID, by: .string(Self.bundle)))
        let (controller, _, _, _) = try controller(concealed: [])
        #expect(controller.snapshot(for: Self.key) == Self.snapshot(), "unchanged, as before #263")
    }

    @Test("A snapshot in the app's namespace, with its host as owner, is checked by its source and stays as it is")
    func hostOwnedSnapshotIsCheckedBySource() throws {
        let hostPID: pid_t = 300
        let hosted = MenuBarItem(
            tag: Self.snapshot().tag, windowID: 7, ownerPID: hostPID, sourcePID: Self.newPID,
            bounds: Self.snapshot().bounds, title: "GE1", isOnScreen: true
        )
        let host = RunningApplicationSnapshot.App(pid: hostPID, bundleIdentifier: SharedConstants.menuBarHostingBundleID, localizedName: nil)
        #expect(RunningApplicationSnapshot.make([host]).namespacesByPID[hostPID] == .menuBarAgent)
        for concealed in [[], [Self.bundle]] as [Set<String>] {
            let (controller, _, _, _) = try controller(retained: hosted, concealed: concealed, others: [host])
            #expect(controller.snapshot(for: Self.key) == hosted, "concealed: \(!concealed.isEmpty)")
        }
    }

    /// A snapshot the walk filed under MenuBarAgent, with the PIDs given, retained and assigned Hidden.
    private func hostedController(owner: pid_t, source: pid_t?, others: [RunningApplicationSnapshot.App]) throws -> (RebrabSectionController, MenuBarItem) {
        let item = MenuBarItem(
            tag: MenuBarItemTag(namespace: .menuBarAgent, title: "Hosted", instanceIndex: 0), windowID: 11, ownerPID: owner, sourcePID: source,
            bounds: CGRect(x: 90, y: 0, width: 24, height: 24), title: "Hosted", isOnScreen: true
        )
        let defaults = try #require(suites.make())
        SectionLayoutRecord(savedOrder: ["hidden": [item.canonicalIdentifier]]).save(to: defaults)
        RetainedSnapshots.save([item.canonicalIdentifier: item], to: defaults)
        let controller = RebrabSectionController(context: Context(), hider: Hider(), defaults: defaults, ownBundleIDs: [])
        controller.ownerlessInputs.concealed = { [Self.bundle] }
        controller.noteRunning(.make(others))
        return (controller, item)
    }

    @Test("A hosted snapshot as the walk files it, under MenuBarAgent with another app's element PID, is published with no process (#283)")
    func axHostedSnapshotIsJudgedByItsHost() throws {
        // The walk gives the element's PID as owner and source; here it's another app's.
        let (controller, item) = try hostedController(owner: Self.oldPID, source: Self.oldPID, others: [Self.otherApp])
        #expect(item.tag.isSystemItem, "a host's namespace")
        #expect(controller.snapshot(for: item.canonicalIdentifier) == RebrabSectionController.withoutProcess(item))
    }

    @Test("A hosted snapshot whose source PID another app now has is published with no process, and a press resolves the host or is refused (#283)")
    func hostedReusedSourceIsJudgedByItsHost() throws {
        let agent = RunningApplicationSnapshot.App(pid: 300, bundleIdentifier: SharedConstants.menuBarHostingBundleID, localizedName: nil)
        let (controller, item) = try hostedController(owner: 300, source: Self.oldPID, others: [agent, Self.otherApp])
        let published = try #require(controller.snapshot(for: item.canonicalIdentifier))
        #expect(published == RebrabSectionController.withoutProcess(item), "judged by its source, which isn't the host's")
        let manager = MenuBarItemManager(barSettling: BarSettling())
        func resolved(_ pids: [String: [pid_t]]) -> MenuBarItem? {
            ConcealedPress.$runningPIDs.withValue({ pids[$0] ?? [] }) { manager.resolvedForClick(published) }
        }
        #expect(resolved([SharedConstants.menuBarHostingBundleID: [300]])?.sourcePID == 300, "the host's one process")
        #expect(resolved([SharedConstants.menuBarHostingBundleID: [300, 301], "com.example.other": [Self.oldPID]]) == nil, "two hosts: refused")
    }

    @Test("An app with no bundle ID is matched by the namespace the walk gives it, its name")
    func namedAppMatches() {
        let reads = RunningApplicationSnapshot.make([.init(pid: 4300, bundleIdentifier: nil, localizedName: "tool")])
        let tool = MenuBarItemAXProvider.namespace(forBundleIdentifier: nil, localizedName: "tool")
        #expect(reads.isProcess(4300, of: tool))
        #expect(!reads.isReused(4300, by: tool))
        #expect(reads.isReused(4300, by: .string(Self.bundle)))
    }

    @Test("A reused PID of a concealed app that runs twice: no process, no ownerless copy, and a press is refused")
    func reusedPIDTwoCopies() throws {
        let (controller, _, _, _) = try controller(running: [Self.newPID, Self.newPID + 1], others: [Self.otherApp])
        let published = try #require(controller.snapshot(for: Self.key))
        #expect(published == RebrabSectionController.withoutProcess(Self.snapshot()), "no single copy to make an ownerless one for")
        #expect(RebrabSectionController.isOwnerless(ItemOwnerLookup.resolving(published) { _ in [Self.newPID, Self.newPID + 1] }))
    }

    @Test("Before a pass has read the running apps, a snapshot is published as it is: the controller reads none itself")
    func nothingIsReadBeforeAPass() throws {
        let (controller, _, _, _) = try controller(others: [Self.otherApp])
        controller.ownerlessInputs.running = nil
        #expect(controller.snapshot(for: Self.key) == Self.snapshot())
    }

    @Test("A pass judges a snapshot's PID and its liveness by the one read: the controller takes the read it filters by")
    func onePassOneRead() throws {
        let (controller, _, _, _) = try controller(concealed: [])
        var empty = MenuBarItemCache(displayID: 1)
        empty[.visible] = []
        func pass(_ running: RunningApplicationSnapshot) -> [MenuBarItem] {
            let cache = empty.rebucketedLive(backend: RebrabMenuBarBackend(), hider: controller, allowsAlwaysHidden: true, running: running)
            #expect(controller.ownerlessInputs.running == running, "the controller took this pass's read")
            return cache[.hidden]
        }
        // The app at the PID matches, but liveness doesn't list the PID: one read can't say both, so it's gone.
        let matchedUnlisted = RunningApplicationSnapshot(
            processIDs: [], bundleIdentifiers: [], namespacesByPID: [Self.oldPID: .string(Self.bundle)]
        )
        #expect(pass(matchedUnlisted).isEmpty, "kept as is, then dropped by the same read")
        // The PID runs as another app, and GE1's app runs: cleared, then kept by its bundle.
        let reused = RunningApplicationSnapshot.make(Self.gate([Self.newPID]) + [Self.otherApp])
        #expect(pass(reused).map(RebrabSectionController.isOwnerless) == [true])
        // The PID runs as GE1's app: kept with it.
        #expect(pass(.make(Self.gate([Self.oldPID]))).map(\.ownerPID) == [Self.oldPID])
    }

    // MARK: #263, every caller gets the published snapshot

    /// The files that call the controller's `snapshot(for:)`: rebucketing, the missing-item message, the macOS 27 reset,
    /// and a folder's note of a member that isn't running (#291).
    private nonisolated static let snapshotCallers: Set<String> = [
        "RebrabMenuBarBackend.swift", "MenuBarManager+MissingItem.swift", "MenuBarItemManager+LayoutReset.swift",
        "GroupFolders+PriorSections.swift",
    ]

    @Test("Each caller's seam gives the published snapshot: a reused PID is cleared before rebucketing, a missing-item name or a reset reads it")
    func callersGetThePublishedSnapshot() throws {
        for concealed in [[], [Self.bundle]] as [Set<String>] {
            let (controller, _, _, _) = try controller(concealed: concealed, others: [Self.otherApp])
            // RebrabMenuBarBackend asks through HidingStateProviding, LayoutReset through MenuBarSectionControlling,
            // MenuBarManager+MissingItem through the controller itself.
            let seams: [MenuBarItem?] = [
                (controller as any HidingStateProviding).snapshot(for: Self.key),
                (controller as any MenuBarSectionControlling).snapshot(for: Self.key),
                controller.snapshot(for: Self.key),
            ]
            let published = try #require(seams[0])
            #expect(RebrabSectionController.isOwnerless(published), "concealed: \(!concealed.isEmpty)")
            #expect(seams.allSatisfy { $0 == published })
            #expect(self.published(controller)[.hidden] == [published], "rebucketing lists it")
        }
    }

    @Test("Only those callers ask for a snapshot, and nothing outside the controller reads its retained snapshots")
    func noCallerReadsTheRetainedSnapshot() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let thaw = root.appendingPathComponent("Thaw")
        let files = try #require(FileManager.default.enumerator(at: thaw, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(files.count > 100, "the app's sources were found")
        let call = try NSRegularExpression(pattern: #"\bsnapshot\(for: (?!appState\)|item[,)])"#)
        // This is the controller's stored dictionary. Calls such as TriggerHoldSnapshot.retained(...)
        // are unrelated methods. A dictionary read (including a subscript) must still be caught.
        let read = try NSRegularExpression(pattern: #"\.retained\b(?!\()|RetainedSnapshots\.load\("#)
        for access in ["controller.retained", "controller.retained[id]", "RetainedSnapshots.load()"] {
            #expect(read.firstMatch(in: access, range: NSRange(access.startIndex..., in: access)) != nil)
        }
        var callers: Set<String> = [], readers: Set<String> = []
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            let range = NSRange(source.startIndex..., in: source)
            let name = file.lastPathComponent
            let calls = call.matches(in: source, range: range).filter { match in
                let line = (source as NSString).lineRange(for: match.range)
                return !(source as NSString).substring(with: line).contains("func snapshot(for")
            }
            if !calls.isEmpty { callers.insert(name) }
            if !name.hasPrefix("RebrabSectionController"), read.firstMatch(in: source, range: range) != nil { readers.insert(name) }
        }
        #expect(callers == Self.snapshotCallers, "a new caller: check it gets the published snapshot")
        #expect(readers.isEmpty, "the retained snapshots leave the controller only through snapshot(for:)")
    }

    // MARK: #262's follow-up: the menu-open check and the editor

    @Test("A menu-open check for an ownerless snapshot asks for any open menu, not for PID 0's")
    func menuOpenCheckFallsBackToAnyMenu() throws {
        let made = try #require(RebrabSectionController.ownerless(for: Self.snapshot(), runningPIDs: [Self.newPID], concealed: [Self.bundle]))
        #expect(AppSectionControlContext.menuOwners(of: made) == nil, "any open menu holds it")
        #expect(AppSectionControlContext.menuOwners(of: nil) == nil, "as for an item no longer listed")
        #expect(AppSectionControlContext.menuOwners(of: Self.snapshot(pid: Self.newPID)) == [Self.newPID], "a walked item asks its process")
        let sourceOnly = MenuBarItem(
            tag: Self.snapshot().tag, windowID: 7, ownerPID: 0, sourcePID: Self.newPID, bounds: .zero, title: "GE1", isOnScreen: true
        )
        #expect(AppSectionControlContext.menuOwners(of: sourceOnly) == [Self.newPID], "a known source is enough; PID 0 is left out")
    }

    @Test("The editor says an ownerless snapshot's app runs while it does, and not once it doesn't")
    func editorReadsTheAppByBundle() throws {
        let bundle = try #require(Bundle.main.bundleIdentifier, "the test host runs under its bundle")
        func copy(of bundle: String) throws -> MenuBarItem {
            let live = Self.snapshot(pid: Self.oldPID, bundle: bundle)
            return try #require(RebrabSectionController.ownerless(for: live, runningPIDs: [Self.newPID], concealed: [bundle]))
        }
        let running = LayoutItemAppDetails(item: try copy(of: bundle))
        #expect(running.isRunning, "the test host runs under this bundle")
        #expect(running.name?.isEmpty == false)
        #expect(!LayoutItemAppDetails(item: try copy(of: "com.example.not-installed")).isRunning)
        #expect(LayoutItemAppDetails.ownerlessApp(of: Self.snapshot(pid: Self.oldPID, bundle: bundle)) == nil, "only for an ownerless item")
    }
}
