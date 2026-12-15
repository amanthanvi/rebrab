//
//  StandInMergeSupport.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

/// A hiding backend that records each plan it is handed.
@MainActor
final class StandInMergeHider: SectionHiding {
    var unavailableReason: String?
    var isPerApp = false
    var perAppHidden: Set<String> = []
    var perAppUntracked: Set<String> = []
    var perAppChangedExternally: Set<String> = []
    private(set) var plans: [HidingPlan] = []

    var hidden: Set<String> {
        plans.last?.hiddenApps ?? []
    }

    func apply(_ plan: HidingPlan, presenting _: Set<String>) async -> HidingApplyOutcome {
        plans.append(plan)
        return .applied(plan)
    }

    func userWantsHidden(_: Set<String>) { /* Not used. */ }
}

/// The app side of the controller, answered from fields.
@MainActor
final class StandInMergeContext: SectionControlContext {
    var liveItems: [MenuBarItem] = []
    var savedSectionOrder: [String: [String]] = [:]
    var tempShowInterval: TimeInterval = 1
    var isOrderApplyPending = false
    var openMenus: Set<String> = []
    func isMenuOpen(forItem identifier: String) async -> Bool { openMenus.contains(SectionLayoutRecord.key(identifier)) }
    func hidingDidChange() { /* Not used. */ }
    func revealWillStart(alreadyRevealed _: Bool) { /* Not used. */ }
    func restoreOrder(revealing _: MenuBarSectionName) async { /* Not used. */ }
    func orderDidCommit() { /* Not used. */ }
}

/// One app with one icon on the bar, titled PA, and its walk's stand-in key `Item-0` in the record beside PA's (#296).
/// Every condition of the proof holds as made: the walk lists PA alone, the read draws one entry for its one process on
/// the cache's display, the table holds one key for it (`status:com.example.gate::PA`), and the read is fresh. A test
/// changes one thing. Caches are built through `rebucketedLive`, so retained snapshots are published as the app's are.
@MainActor
final class StandInMergeFixture {
    static let bundle = "com.example.gate"
    static let pid: pid_t = 41
    static let bar = CGRect(x: 0, y: 0, width: 2000, height: 33)
    static let chevron = CGRect(x: 995, y: 1, width: 18, height: 30)

    let bundle: String
    let controller: RebrabSectionController
    let hider: StandInMergeHider
    let context: StandInMergeContext
    let defaults: UserDefaults
    var now = ContinuousClock.now
    lazy var takenAt = now
    var snapshot: MenuBarSnapshot?
    var table: PositionTable?
    var running: RunningApplicationSnapshot
    var gates = StandInMerge.AppGates()
    var laneRefused = false
    private(set) var laneEntries = 0
    /// The cache's display: 1 is the bar's, any other is elsewhere, nil names none.
    var displayID: CGDirectDisplayID? = 1

    var standIn: String { "\(bundle):Item-0" }
    var titled: String { "\(bundle):PA" }

    init(
        _ suites: ScratchSuites,
        saved: [String: [String]]? = nil,
        bundle: String = StandInMergeFixture.bundle,
        retained: [MenuBarItem] = [],
        own: Set<String> = ["com.rebrab"]
    ) throws {
        self.bundle = bundle
        let defaults = try #require(suites.make())
        self.defaults = defaults
        let snapshots = Dictionary(uniqueKeysWithValues: retained.map { ($0.canonicalIdentifier, $0) })
        RetainedSnapshots.save(snapshots, to: defaults)
        RetainedSnapshotPrune.save(snapshots.mapValues { _ in Date() }, to: defaults)
        let context = StandInMergeContext(), hider = StandInMergeHider()
        context.savedSectionOrder = saved ?? ["visible": ["\(bundle):Item-0"], "hidden": ["\(bundle):PA"]]
        self.context = context
        self.hider = hider
        running = RunningApplicationSnapshot(processIDs: [Self.pid], bundleIdentifiers: [bundle], bundleIdentifiersByPID: [Self.pid: bundle])
        controller = RebrabSectionController(context: context, hider: hider, defaults: defaults, ownBundleIDs: own)
        controller.listing.read = { _ in nil }
        controller.listing.displayBounds = { $0 == 1 ? Self.bar : CGRect(x: 4000, y: 0, width: 1000, height: 33) }
        snapshot = Self.snapshot([Self.entry(bundle: bundle)])
        table = Self.table(["status:\(bundle)::PA"])
        controller.standInMerge.environment = StandInMergeEnvironment(
            reading: { [weak self] in self?.reading },
            freshReading: { [weak self] in self?.reading },
            gates: { [weak self] in self?.gates ?? StandInMerge.AppGates() },
            enterLane: { [weak self] in
                guard let self, !laneRefused else { return nil }
                laneEntries += 1
                return {}
            },
            now: { [weak self] in self?.now ?? .now }
        )
    }

    var reading: BarObservation.Reading {
        BarObservation.Reading(generation: 1, takenAt: takenAt, finishedAt: takenAt, snapshot: snapshot, table: table)
    }

    // MARK: Passes

    /// One accepted scan that walked these items: rebucketed and published, the merge's work item waited for, then the
    /// plan applied.
    func pass(_ walked: [MenuBarItem]) async {
        var walk = MenuBarItemCache(displayID: displayID)
        walk[.visible] = walked
        let cache = walk.rebucketedLive(backend: RebrabMenuBarBackend(), hider: controller, allowsAlwaysHidden: true, running: running)
        context.liveItems = cache.managedItems
        controller.cacheDidPublish(cache)
        await controller.standInMerge.task?.value
        await controller.applyNow()
    }

    /// Passes that walk PA alone.
    func passes(_ count: Int, walking walked: [MenuBarItem]? = nil) async {
        for _ in 0 ..< count {
            await pass(walked ?? [Self.titled(bundle: bundle)])
        }
    }

    var assignment: [String: MenuBarSectionName] {
        controller.sectionAssignment
    }

    // MARK: Items and reads

    /// The app's icon as the walk lists it once drawn.
    static func titled(_ title: String = "PA", bundle: String = StandInMergeFixture.bundle, pid: pid_t = StandInMergeFixture.pid, x: CGFloat = 900) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string(bundle), title: title, instanceIndex: 0),
            windowID: CGWindowID(x) + 1, ownerPID: pid, sourcePID: pid,
            bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: title, isOnScreen: true
        )
    }

    /// The walk's stand-in for the app's one folded icon: `Item-0`, on the window ID the walk derives from that title.
    static func standInItem(bundle: String = StandInMergeFixture.bundle, pid: pid_t = StandInMergeFixture.pid) -> MenuBarItem {
        let namespace = MenuBarItemTag.Namespace.string(bundle)
        let windowID = MenuBarItemAXProvider.syntheticWindowID(namespace: namespace, title: "Item-0", instanceIndex: 0)
        return MenuBarItem(
            tag: MenuBarItemTag(namespace: namespace, title: "Item-0", windowID: windowID, instanceIndex: 0),
            windowID: windowID, ownerPID: pid, sourcePID: nil,
            bounds: CGRect(x: 960, y: 0, width: 32, height: 24), title: "Item-0", isOnScreen: true
        )
    }

    /// The app's entry on MenuBarAgent's bar: drawn at x 900, or folded left of the chevron at 960.
    static func entry(
        bundle: String = StandInMergeFixture.bundle,
        pid: pid_t = StandInMergeFixture.pid,
        x: CGFloat = 900,
        index: Int = 0,
        path: String? = "/Applications/Gate.app",
        executable: String? = "Gate"
    ) -> DrawnItem {
        DrawnItem(kind: .statusItem, frame: CGRect(x: x, y: 0, width: 24, height: 33), ownerPID: pid, bundleID: bundle,
                  bundlePath: path, executableName: executable, childIndex: index)
    }

    /// The entries, then the Clock, and the chevron when folded is set.
    static func snapshot(_ entries: [DrawnItem], folded: Bool = false) -> MenuBarSnapshot {
        var items = entries
        items.append(DrawnItem(kind: .systemItem, frame: CGRect(x: 1840, y: 0, width: 151, height: 33), ownerPID: 1,
                               identifier: "com.apple.menuextra.clock", childIndex: 90))
        if folded {
            items.append(DrawnItem(kind: .overflowIndicator, frame: chevron, ownerPID: 1, identifier: ItemResolver.overflowIndicatorIdentifier, childIndex: 91))
        }
        return MenuBarSnapshot(agentPID: 1, barFrame: bar, items: items)
    }

    /// The Clock's key and these, each further left than the one before.
    static func table(_ keys: [String]) -> PositionTable {
        var raw: [String: PlistValue] = ["module:Clock": .real(0)]
        for (index, key) in keys.enumerated() {
            raw[key] = .real(Double(1000 + 100 * index))
        }
        return PositionTable(raw: raw)
    }

    /// The fixture as the folded form has it: the walk lists the stand-in, and the read draws the app's entry folded.
    func fold() {
        snapshot = Self.snapshot([Self.entry(bundle: bundle, x: 960)], folded: true)
    }
}
