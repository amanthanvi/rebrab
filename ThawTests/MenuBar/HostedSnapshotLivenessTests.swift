//
//  HostedSnapshotLivenessTests.swift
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
private final class HostHider: SectionHiding {
    var unavailableReason: String?
    var isPerApp = false
    var perAppHidden: Set<String> = []
    var perAppUntracked: Set<String> = []
    var perAppChangedExternally: Set<String> = []
    func userWantsHidden(_: Set<String>) { /* Not asked here. */ }
    func apply(_ plan: HidingPlan, presenting _: Set<String>) async -> HidingApplyOutcome {
        .applied(plan)
    }
}

@MainActor
private final class HostContext: SectionControlContext {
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

/// What a press handed each press method: the items `own` got, the PIDs `hosted` got, what `showMenu` got, and the
/// PIDs each fresh read asked about.
@MainActor
private final class PressLog {
    var own: [MenuBarItem] = []
    var hosted: [pid_t] = []
    var shown: [(item: MenuBarItem, pid: pid_t)] = []
    var freshReads: [Set<pid_t>] = []
    /// What `resolvedForClick` made of the item; nil when it refused it.
    var resolved: MenuBarItem?

    /// Every PID any press method was handed, and every PID a fresh read asked about.
    var everyPID: Set<pid_t> {
        Set(own.flatMap(\.reactionPIDs)).union(hosted).union(shown.flatMap { $0.item.reactionPIDs.union([$0.pid]) })
            .union(freshReads.flatMap(\.self))
    }
}

/// One row of the rule: a retained snapshot, the apps the pass read and what it's published as.
nonisolated private struct HostRow: CustomTestStringConvertible, Sendable {
    let name: String
    let tag: MenuBarItemTag
    let owner: pid_t
    let source: pid_t?
    let running: [RunningApplicationSnapshot.App]
    var concealed: Set<String> = []
    let noProcess: Bool
    var testDescription: String {
        name
    }
}

// MARK: - The suite

/// #283: a host's snapshot (`MenuBarItemTag.isSystemItem`, by tag, but Rebrab's own and a generic MenuBarAgent title) is
/// judged by whether its host runs, not by its recorded PID. Whose process the PID is now is read from the pass's one
/// read of the running apps; when it isn't the host's own, the snapshot is published with no process. The liveness
/// filter then keeps it while the host's bundle runs, and every press reads the host afresh and presses only the live
/// item under the key (`exactPressTarget`), so neither a reused PID nor the old frame is ever pressed.
///
/// Every PID is ≥ 100000 and none is read from the machine: the running apps are injected.
@MainActor
@Suite("A host's snapshot is judged by its host, not by its recorded PID (#283)", .serialized, .scratchDefaults)
struct HostedSnapshotLivenessTests {
    private let suites = ScratchSuites(prefix: "HostedSnapshotLiveness")

    private nonisolated static let oldPID: pid_t = 100_600
    private nonisolated static let newPID: pid_t = 100_601
    private nonisolated static let clientPID: pid_t = 100_620
    private nonisolated static let rebrabPID: pid_t = 100_650
    private nonisolated static let otherBundle = "com.example.other"
    private nonisolated static let hostBundle = SharedConstants.menuBarHostingBundleID

    private nonisolated static func app(_ pid: pid_t, _ bundle: String?, _ name: String? = nil) -> RunningApplicationSnapshot.App {
        .init(pid: pid, bundleIdentifier: bundle, localizedName: name ?? bundle)
    }

    private nonisolated static func agent(_ pid: pid_t) -> RunningApplicationSnapshot.App {
        app(pid, hostBundle, "MenuBarAgent")
    }

    private nonisolated static let soundTag = MenuBarItemTag(namespace: .menuBarAgent, title: "Sound", instanceIndex: 0)

    /// An item with tag at x, owner and source as given.
    private nonisolated static func item(
        _ tag: MenuBarItemTag = soundTag, owner: pid_t, source: pid_t?, x: CGFloat = 400, windowID: CGWindowID = 41
    ) -> MenuBarItem {
        MenuBarItem(
            tag: tag, windowID: windowID, ownerPID: owner, sourcePID: source,
            bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: tag.title, isOnScreen: true
        )
    }

    /// The hidden module as the walk filed it before the restart: MenuBarAgent's element, under its PID.
    private nonisolated static let sound = item(owner: oldPID, source: oldPID)
    private nonisolated static var key: String {
        sound.canonicalIdentifier
    }

    /// A controller whose record puts each retained snapshot in Hidden, its store holding them as a launch finds them, and
    /// the pass read given.
    private func controller(
        retained: [MenuBarItem] = [sound],
        running: [RunningApplicationSnapshot.App],
        concealed: Set<String> = []
    ) throws -> (RebrabSectionController, HostContext, UserDefaults) {
        let defaults = try #require(suites.make())
        SectionLayoutRecord(savedOrder: ["hidden": retained.map(\.canonicalIdentifier)]).save(to: defaults)
        RetainedSnapshots.save(Dictionary(uniqueKeysWithValues: retained.map { ($0.canonicalIdentifier, $0) }), to: defaults)
        let context = HostContext()
        let controller = RebrabSectionController(context: context, hider: HostHider(), defaults: defaults, ownBundleIDs: [])
        controller.ownerlessInputs.concealed = { concealed }
        controller.noteRunning(.make(running))
        return (controller, context, defaults)
    }

    /// One cache pass, as `cacheItemsRegardless` makes it: the walk's items, rebucketed by the record with the controller's
    /// snapshots for keys the walk didn't list, then kept to running owners by the same read.
    private func pass(
        _ controller: RebrabSectionController, walked: [MenuBarItem] = [], running: [RunningApplicationSnapshot.App]
    ) -> MenuBarItemCache {
        var walk = MenuBarItemCache(displayID: 1)
        walk[.visible] = walked
        return walk.rebucketedLive(backend: RebrabMenuBarBackend(), hider: controller, allowsAlwaysHidden: true, running: .make(running))
    }

    // MARK: 1. The rule

    private nonisolated static let rows: [HostRow] = [
        HostRow(name: "MenuBarAgent, the PID is the host's own", tag: soundTag, owner: oldPID, source: oldPID, running: [agent(oldPID)], noProcess: false),
        HostRow(name: "MenuBarAgent restarted: the PID is gone", tag: soundTag, owner: oldPID, source: oldPID, running: [agent(newPID)], noProcess: true),
        HostRow(
            name: "MenuBarAgent restarted: another app has the PID", tag: soundTag, owner: oldPID, source: oldPID,
            running: [agent(newPID), app(oldPID, otherBundle)], noProcess: true
        ),
        HostRow(
            name: "a client's element PID, the client live", tag: soundTag, owner: clientPID, source: clientPID,
            running: [agent(newPID), app(clientPID, "com.example.client")], noProcess: true
        ),
        HostRow(
            name: "the owner is the host, the source another app's", tag: soundTag, owner: newPID, source: oldPID,
            running: [agent(newPID), app(oldPID, otherBundle)], noProcess: true
        ),
        HostRow(name: "a reboot: every PID is new", tag: soundTag, owner: oldPID, source: oldPID, running: [agent(100_700)], noProcess: true),
        HostRow(
            name: "a reboot that gave the new host the old PID", tag: soundTag, owner: oldPID, source: oldPID, running: [agent(oldPID)],
            noProcess: false
        ),
        HostRow(
            name: "Control Center restarted", tag: MenuBarItemTag(namespace: .controlCenter, title: "Focus", instanceIndex: 0),
            owner: oldPID, source: oldPID, running: [app(newPID, "com.apple.controlcenter")], noProcess: true
        ),
        HostRow(
            name: "Control Center concealed and restarted: #231's branch first, the same copy",
            tag: MenuBarItemTag(namespace: .controlCenter, title: "Focus", instanceIndex: 0), owner: oldPID, source: oldPID,
            running: [app(newPID, "com.apple.controlcenter")], concealed: ["com.apple.controlcenter"], noProcess: true
        ),
        HostRow(
            name: "SystemUIServer restarted", tag: MenuBarItemTag(namespace: .systemUIServer, title: "Extra", instanceIndex: 0),
            owner: oldPID, source: oldPID, running: [app(newPID, "com.apple.systemuiserver")], noProcess: true
        ),
        HostRow(
            name: "Weather restarted", tag: MenuBarItemTag(namespace: .weather, title: "Weather", instanceIndex: 0),
            owner: oldPID, source: oldPID, running: [app(newPID, "com.apple.weather.menu")], noProcess: true
        ),
        HostRow(
            name: "GamePolicyAgent restarted", tag: MenuBarItemTag(namespace: .gamePolicyAgent, title: "Item-0", instanceIndex: 0),
            owner: oldPID, source: oldPID, running: [app(newPID, nil, "GamePolicyAgent")], noProcess: true
        ),
        HostRow(
            name: "a Rebrab item filed under MenuBarAgent is judged as MenuBarAgent's, by tag", tag: soundTag, owner: rebrabPID,
            source: rebrabPID, running: [agent(newPID), app(rebrabPID, ThawMenuBarIdentity.bundleIdentifier)], noProcess: true
        ),
        HostRow(
            name: "Rebrab's own, its PID gone", tag: MenuBarItemTag(namespace: .thaw, title: "Spacer", instanceIndex: 0),
            owner: oldPID, source: oldPID, running: [app(newPID, ThawMenuBarIdentity.bundleIdentifier)], noProcess: false
        ),
        HostRow(
            name: "Rebrab's own, its PID another app's", tag: MenuBarItemTag(namespace: .thaw, title: "Spacer", instanceIndex: 0),
            owner: oldPID, source: oldPID, running: [app(newPID, ThawMenuBarIdentity.bundleIdentifier), app(oldPID, otherBundle)],
            noProcess: false
        ),
        HostRow(
            name: "a generic MenuBarAgent title, its PID gone", tag: MenuBarItemTag(namespace: .menuBarAgent, title: "Item-0", instanceIndex: 0),
            owner: oldPID, source: oldPID, running: [agent(newPID)], noProcess: false
        ),
        HostRow(
            name: "an app's item with the host as owner: checked by its source, which runs as the app",
            tag: MenuBarItemTag(namespace: .string("com.example.app"), title: "App", instanceIndex: 0), owner: newPID, source: clientPID,
            running: [agent(newPID), app(clientPID, "com.example.app")], noProcess: false
        ),
    ]

    @Test("A host's snapshot is published with no process exactly when its PID isn't its host's own", arguments: rows)
    fileprivate func rule(_ row: HostRow) throws {
        let snapshot = Self.item(row.tag, owner: row.owner, source: row.source)
        let (controller, _, _) = try controller(retained: [snapshot], running: row.running, concealed: row.concealed)
        let published = try #require(controller.snapshot(for: snapshot.canonicalIdentifier))
        if row.noProcess {
            #expect(published == RebrabSectionController.withoutProcess(snapshot))
        } else {
            #expect(published == snapshot)
        }
    }

    @Test("A generic MenuBarAgent title stays as it is, so it stays transient and unmanaged")
    func genericTitleStaysExcluded() throws {
        let generic = Self.item(MenuBarItemTag(namespace: .menuBarAgent, title: "Item-0", instanceIndex: 0), owner: Self.oldPID, source: Self.oldPID)
        #expect(generic.sectionManagementPolicy == .excluded)
        #expect(RebrabSectionController.withoutProcess(generic).sectionManagementPolicy != .excluded, "a copy with no process would be managed")
        let (controller, _, _) = try controller(retained: [generic], running: [Self.agent(Self.newPID)])
        #expect(controller.snapshot(for: generic.canonicalIdentifier)?.sectionManagementPolicy == .excluded)
    }

    @Test("GamePolicyAgent's copy is dropped by the pass: no running app reports its name as a bundle identifier")
    func gamePolicyAgentDrops() throws {
        let tag = MenuBarItemTag(namespace: .gamePolicyAgent, title: "Item-0", instanceIndex: 0)
        let game = Self.item(tag, owner: Self.oldPID, source: Self.oldPID)
        let running = [Self.app(Self.newPID, nil, "GamePolicyAgent")]
        let (controller, _, _) = try controller(retained: [game], running: running)
        #expect(tag.namespace.bundleIdentifier == "GamePolicyAgent", "it has a string, not no bundle")
        #expect(pass(controller, running: running)[.hidden].isEmpty)
    }

    // MARK: 2. A host restart, through publication

    @Test("A host restart: the module stays listed with no process, the store keeps the walked PID, and no host drops it")
    func hostRestart() async throws {
        let (controller, context, defaults) = try controller(running: [Self.agent(Self.oldPID)])
        let manager = MenuBarItemManager(barSettling: BarSettling())
        func publish(_ running: [RunningApplicationSnapshot.App]) -> MenuBarItemCache {
            let cache = pass(controller, running: running)
            RulesController.$override.withValue(.init(controller: controller)) { manager.publishItemCache(cache) }
            return cache
        }
        #expect(publish([Self.agent(Self.oldPID)])[.hidden] == [Self.sound], "before the restart: as it is")

        let restarted = publish([Self.agent(Self.newPID)])
        #expect(restarted[.hidden] == [RebrabSectionController.withoutProcess(Self.sound)], "kept while the host runs, with no process")
        context.liveItems = restarted.managedItems
        await controller.applyNow()
        #expect(controller.retained[Self.key]?.ownerPID == Self.oldPID, "neither publication nor an application retains the copy")
        #expect(RetainedSnapshots.load(from: defaults)[Self.key]?.ownerPID == Self.oldPID)

        #expect(publish([])[.hidden].isEmpty, "a pass that reads no MenuBarAgent drops it")
        #expect(publish([Self.agent(Self.newPID)])[.hidden].count == 1, "and the next one lists it again")
    }

    @Test("A pass judges a host's snapshot by its one read: a PID the read files under the host but doesn't list is dropped")
    func onePassOneRead() throws {
        let (controller, _, _) = try controller(running: [])
        var empty = MenuBarItemCache(displayID: 1)
        empty[.visible] = []
        let matchedUnlisted = RunningApplicationSnapshot(
            processIDs: [], bundleIdentifiers: [], namespacesByPID: [Self.oldPID: .menuBarAgent]
        )
        let cache = empty.rebucketedLive(backend: RebrabMenuBarBackend(), hider: controller, allowsAlwaysHidden: true, running: matchedUnlisted)
        #expect(controller.ownerlessInputs.running == matchedUnlisted)
        #expect(cache[.hidden].isEmpty, "kept as it is, then dropped by the same read")
    }

    // MARK: 3. Capture keeps the placement

    @Test("After a host restart a profile capture records the module under Hidden, and the concealed order write still leaves it out")
    func captureKeepsTheModule() throws {
        let (controller, _, _) = try controller(running: [Self.agent(Self.newPID)])
        let manager = MenuBarItemManager(barSettling: BarSettling())
        manager.itemCache = pass(controller, running: [Self.agent(Self.newPID)])
        let order = RulesController.$override.withValue(.init(controller: controller)) {
            manager.computeSectionOrder(from: manager.layoutListing(hider: controller, allowsAlwaysHidden: true))
        }
        #expect(order[manager.sectionKey(for: .hidden)]?.contains(Self.sound.uniqueIdentifier) == true)
        let copy = RebrabSectionController.withoutProcess(Self.sound)
        #expect(MenuBarItemManager.concealedOrderPairing([copy]).isEmpty)
    }

    // MARK: 4. The residual

    @Test("The copy isn't pruned while its host runs: it's dated as drawn, and a host is always installed")
    func residualIsNotPruned() async throws {
        let (controller, context, defaults) = try controller(running: [Self.agent(Self.newPID)])
        let start = Date(timeIntervalSince1970: 2_000_000_000)
        let later = start.addingTimeInterval(RetainedSnapshotPrune.maximumAge + 24 * 60 * 60)
        RetainedSnapshotPrune.save([Self.key: start], to: defaults)
        controller.retainedLastSeen = [Self.key: start]
        controller.pruneInputs = .init(savedLayoutIdentifiers: { [] }, isAppInstalled: { _ in false }, now: { later })
        context.liveItems = pass(controller, running: [Self.agent(Self.newPID)]).managedItems
        #expect(context.liveItems.map(RebrabSectionController.isOwnerless) == [true])
        controller.pruneRetainedSnapshotsNow()
        #expect(controller.retained[Self.key] != nil, "the published copy counts as drawn, so its date is today")
        #expect(RetainedSnapshotPrune.load(from: defaults)[Self.key] == later)
        // Undrawn for 30 days, it would still be kept: its owner is the host, and the host is installed.
        let expired = RetainedSnapshotPrune.expired(
            retained: [Self.key], lastSeen: [Self.key: start], drawn: [], savedLayoutIdentifiers: [], now: later,
            isInstalled: { $0 == Self.hostBundle }
        )
        #expect(expired.isEmpty)
    }

    @Test("Moving the copy to Visible in Layout removes it: publication lists a snapshot only for a key outside Visible")
    func residualLeavesWhenMovedToVisible() throws {
        let (controller, _, _) = try controller(running: [Self.agent(Self.newPID)])
        #expect(pass(controller, running: [Self.agent(Self.newPID)])[.hidden].count == 1)
        controller.setSection(.visible, identifier: Self.key)
        #expect(controller.sectionAssignment[Self.key] == .visible)
        #expect(pass(controller, running: [Self.agent(Self.newPID)]).managedItems.isEmpty)
    }

    // MARK: 5. A press, from publication

    /// One press of item, as a click hands it on: `resolvedForClick` with the host and every other app's PIDs scripted, then
    /// `pressConcealedItemExactly` (a left click) or `showConcealedItemMenuInPlace` (a right click), with every press method
    /// recorded and fresh reads answered by fresh.
    private func press(
        _ item: MenuBarItem,
        rightClick: Bool = false,
        pids: [String: [pid_t]],
        fresh: @escaping @MainActor @Sendable (Set<pid_t>) -> [MenuBarItem]?
    ) async -> (resolved: MenuBarItem?, log: PressLog) {
        let log = PressLog()
        let manager = MenuBarItemManager(barSettling: BarSettling())
        let wasOwnerless = RebrabSectionController.isOwnerless(item)
        await ConcealedPress.$runningPIDs.withValue({ pids[$0] ?? [] }) {
            await ConcealedPress.$folded.withValue([]) {
                await ConcealedPress.$freshRead.withValue({ item in log.freshReads.append(item.reactionPIDs); return fresh(item.reactionPIDs) }) {
                    await ConcealedPress.$own.withValue({ log.own.append($0); return true }) {
                        await ConcealedPress.$hosted.withValue({ log.hosted.append($0); return true }) {
                            await ConcealedPress.$showMenu.withValue({ log.shown.append(($0, $1)); return true }) {
                                log.resolved = manager.resolvedForClick(item)
                                guard let resolved = log.resolved else { return }
                                if rightClick {
                                    _ = await manager.showConcealedItemMenuInPlaceOutcome(
                                        resolved,
                                        method: .showMenuInPlace,
                                        wasOwnerless: wasOwnerless,
                                        authorization: .unconstrained()
                                    )
                                } else {
                                    _ = await manager.pressConcealedItemExactlyOutcome(
                                        resolved,
                                        wasOwnerless: wasOwnerless,
                                        authorization: .unconstrained()
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
        return (log.resolved, log)
    }

    /// The host's bar after the restart: a neighbour seated where the hidden module was, and the module, drawn again at a new
    /// place under its key.
    private nonisolated static let neighbour = item(
        MenuBarItemTag(namespace: .menuBarAgent, title: "Focus", instanceIndex: 0), owner: newPID, source: newPID, x: 400, windowID: 42
    )
    private nonisolated static let liveSound = item(owner: newPID, source: newPID, x: 460, windowID: 43)
    private nonisolated static let othersItem = item(
        MenuBarItemTag(namespace: .string(otherBundle), title: "Other", instanceIndex: 0), owner: oldPID, source: oldPID, x: 400, windowID: 44
    )

    /// What a fresh read of each process lists: the host's bar under the new PID, the other app's lone item under the old.
    private nonisolated static func bars(_ pids: Set<pid_t>) -> [MenuBarItem]? {
        if pids.contains(newPID) { return [neighbour, liveSound] }
        if pids.contains(oldPID) { return [othersItem] }
        return nil
    }

    private nonisolated static let reusedRead = [agent(newPID), app(oldPID, otherBundle)]
    private nonisolated static let reusedPIDs: [String: [pid_t]] = [hostBundle: [newPID], otherBundle: [oldPID]]

    @Test("A press on a host's snapshot whose PID another app took reaches the live item under its key with the host's PID, never the old PID")
    func pressFromPublication() async throws {
        let (controller, _, _) = try controller(running: Self.reusedRead)
        let published = try #require(pass(controller, running: Self.reusedRead)[.hidden].first)
        #expect(RebrabSectionController.isOwnerless(published))
        let (resolved, log) = await press(published, pids: Self.reusedPIDs, fresh: Self.bars)
        #expect(resolved?.sourcePID == Self.newPID, "resolved to the host's one process")
        #expect(log.own == [Self.liveSound], "the live item under the key, not the neighbour in its old seat")
        #expect(!log.everyPID.contains(Self.oldPID), "the reused PID reaches no press and no read")
        #expect(log.hosted.isEmpty && log.shown.isEmpty)
    }

    @Test("A right click on it shows the live item's menu, never the neighbour's in the copy's old seat, and nothing without one")
    func rightClickFromPublication() async throws {
        let (controller, _, _) = try controller(running: Self.reusedRead)
        let published = try #require(pass(controller, running: Self.reusedRead)[.hidden].first)
        let (_, log) = await press(published, rightClick: true, pids: Self.reusedPIDs, fresh: Self.bars)
        #expect(log.shown.map(\.item) == [Self.liveSound])
        #expect(log.shown.map(\.pid) == [Self.newPID])
        #expect(!log.everyPID.contains(Self.oldPID))
        let (_, hidden) = await press(published, rightClick: true, pids: Self.reusedPIDs) { _ in [Self.neighbour] }
        #expect(hidden.shown.isEmpty && hidden.own.isEmpty, "a hidden module isn't in the host's tree: nothing is shown")
    }

    @Test("A press with the host running twice is refused before anything is pressed")
    func twoHostsRefuse() async throws {
        let (controller, _, _) = try controller(running: Self.reusedRead)
        let published = try #require(pass(controller, running: Self.reusedRead)[.hidden].first)
        let (resolved, log) = await press(published, pids: [Self.hostBundle: [Self.newPID, Self.newPID + 1]], fresh: Self.bars)
        #expect(resolved == nil)
        #expect(log.own.isEmpty && log.hosted.isEmpty && log.shown.isEmpty && log.freshReads.isEmpty)
    }

    @Test("A reboot: every PID gone, the module is listed and a press reaches its live item under the new host")
    func rebootPress() async throws {
        let read = [Self.agent(Self.newPID)]
        let (controller, _, _) = try controller(running: read)
        let published = try #require(pass(controller, running: read)[.hidden].first)
        #expect(RebrabSectionController.isOwnerless(published))
        let (_, log) = await press(published, pids: [Self.hostBundle: [Self.newPID]], fresh: Self.bars)
        #expect(log.own == [Self.liveSound])
    }

    @Test("A client's element PID, the client live: a framed element the host lists is pressed under its key with the client's PID")
    func clientElementPress() async throws {
        let client = Self.item(owner: Self.clientPID, source: Self.clientPID)
        let read = [Self.agent(Self.newPID), Self.app(Self.clientPID, "com.example.client")]
        let (controller, _, _) = try controller(retained: [client], running: read)
        let published = try #require(pass(controller, running: read)[.hidden].first)
        #expect(RebrabSectionController.isOwnerless(published), "judged by its host, not by the client's PID")
        let liveClient = Self.item(owner: Self.clientPID, source: Self.clientPID, x: 460, windowID: 45)
        let (_, log) = await press(published, pids: [Self.hostBundle: [Self.newPID]]) { $0.contains(Self.newPID) ? [Self.neighbour, liveClient] : nil }
        #expect(log.own == [liveClient])
        #expect(log.freshReads == [[Self.newPID]], "the host was read, not the client")
    }

    @Test("The residual: a frameless parked client element the host's read can't list is pressed by nothing, the hosted press included")
    func framelessClientPressesNothing() async throws {
        let client = Self.item(owner: Self.clientPID, source: Self.clientPID)
        let read = [Self.agent(Self.newPID), Self.app(Self.clientPID, "com.example.client")]
        let (controller, _, _) = try controller(retained: [client], running: read)
        let published = try #require(pass(controller, running: read)[.hidden].first)
        // The walk skips a child with no readable frame, so the host's fresh read lists only its other items.
        let (_, log) = await press(published, pids: [Self.hostBundle: [Self.newPID]]) { $0.contains(Self.newPID) ? [Self.neighbour] : nil }
        #expect(log.own.isEmpty && log.hosted.isEmpty && log.shown.isEmpty)
    }

    @Test("A host's snapshot with its live PID is pressed at its live item too, not by its old frame, after the host moved its neighbour there")
    func livePIDHostPressReadsAfresh() async throws {
        let walked = Self.item(owner: Self.newPID, source: Self.newPID)
        let (_, left) = await press(walked, pids: [Self.hostBundle: [Self.newPID]], fresh: Self.bars)
        #expect(left.own == [Self.liveSound], "the live item at its new place")
        let (_, right) = await press(walked, rightClick: true, pids: [Self.hostBundle: [Self.newPID]], fresh: Self.bars)
        #expect(right.shown.map(\.item) == [Self.liveSound])
        let app = Self.item(MenuBarItemTag(namespace: .string("com.example.app"), title: "App", instanceIndex: 0), owner: 100_630, source: 100_630)
        let (_, appPress) = await press(app, pids: [:]) { _ in Issue.record("an app's live item isn't read afresh"); return nil }
        #expect(appPress.own == [app], "an app's live item is pressed as before")
    }

    // MARK: 6. The other PID readers

    @Test("The copy's menu-open check asks for any open menu, and proxy-press never counts it for the app that took its PID")
    func otherPIDReaders() throws {
        let (controller, _, _) = try controller(running: Self.reusedRead)
        let cache = pass(controller, running: Self.reusedRead)
        let published = try #require(cache[.hidden].first)
        #expect(AppSectionControlContext.menuOwners(of: published) == nil)
        #expect(AppDelegate.proxyPressCandidates(in: cache.managedItems, pid: Self.oldPID).isEmpty)
        #expect(AppDelegate.proxyPressCandidates(in: [Self.sound], pid: Self.oldPID) == [Self.sound.uniqueIdentifier], "as a trusted PID was")
    }
}
