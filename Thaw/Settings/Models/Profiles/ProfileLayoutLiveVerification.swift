//
//  ProfileLayoutLiveVerification.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import MenuBarControlCore
import MenuBarModel

/// Reads the record and the same display's bar and table without scheduling repairs or revealing a section.
@MainActor
struct ProfileLayoutLiveVerification {
    let appState: AppState
    let profile: Profile
    let expectedPlace: (spaceKey: String?, displayUUID: String?)
    /// What the apply commits, by item, and its order per section; tests set them to the case they check.
    var sections: [String: MenuBarSectionName]
    var order: [MenuBarSectionName: [String]]

    init(appState: AppState, profile: Profile, expectedPlace: (spaceKey: String?, displayUUID: String?)) {
        self.appState = appState
        self.profile = profile
        self.expectedPlace = expectedPlace
        let layout = profile.menuBarLayout
        // Exactly what the apply commits (A-S5): it writes itemOrder and the map beside it, and with no itemOrder it
        // writes no arrangement, so nothing here is expected. savedSectionOrder is never an order to verify.
        let askedOrder = layout.itemOrder ?? [:]
        let map = askedOrder.isEmpty ? [:] : layout.itemSectionMap ?? [:]
        let resolver = layout.spacerInput.resolver
        let askedIDs = Set(Set(askedOrder.values.joined()).union(map.keys).map { key in
            if resolver.permitsSavedAliases, let id = MenuBarSpacerIdentity.savedID(for: key, knownIDs: resolver.knownIDs) {
                return MenuBarSpacer.identifier(for: id)
            }
            return SectionLayoutRecord.key(key)
        })
        if let controller = appState.menuBarManager.sectionController as? RebrabSectionController {
            let preview = controller.previewProfile(itemSectionMap: map, itemOrder: askedOrder, input: layout.spacerInput)
            sections = Dictionary(askedIDs.map { ($0, preview.record.assignedSection(of: $0) ?? .visible) }, uniquingKeysWith: { first, _ in first })
            order = Dictionary(uniqueKeysWithValues: MenuBarSectionName.allCases.map { section in
                (section, preview.record.members(of: section).filter(askedIDs.contains))
            })
        } else {
            sections = [:]
            order = [:]
        }
    }

    func verdict(report: LayoutApplyReport) async -> ProfileApplyResult.LayoutVerdict {
        guard let controller = appState.menuBarManager.sectionController as? RebrabSectionController else {
            return .unverified(limits: [])
        }
        if let expected = profile.menuBarLayout.spacers, expected != appState.spacerManager.spacers {
            return .failed(.arrangementMismatch, limits: [])
        }
        let display = CGMainDisplayID()
        let first = await Self.readOnce()
        guard stillOnDisplay(display) else { return .interrupted }
        let initial = observations(from: first, display: display, controller: controller, report: report)
        if let (expected, sample) = initial {
            let verdict = compare(expected, first: sample, settled: nil, report: report)
            switch verdict {
            case .applied, .failed(.requiredWriteRefused, _): return verdict
            default: break
            }
        }

        try? await Task.sleep(for: .milliseconds(250))
        guard stillOnDisplay(display) else { return .interrupted }
        let last = await Self.readOnce()
        guard stillOnDisplay(display) else { return .interrupted }
        guard let (expected, settled) = observations(from: last, display: display, controller: controller, report: report) else {
            let limits = initial?.0.limits ?? []
            // With no usable read, the ledger alone can still prove a refused write the profile needed (A-S3). A first
            // read that was usable already asked it about the rows it could compare.
            return initial == nil && report.refusedRequiredOrder(in: nil) ? .failed(.requiredWriteRefused, limits: limits) : .unverified(limits: limits)
        }
        return compare(expected, first: initial?.0 == expected ? initial?.1 : nil, settled: settled, report: report)
    }

    private func compare(
        _ expected: ProfileLayoutVerification.Expected,
        first: ProfileLayoutVerification.Sample?,
        settled: ProfileLayoutVerification.Sample?,
        report: LayoutApplyReport
    ) -> ProfileApplyResult.LayoutVerdict {
        ProfileLayoutVerification.verdict(
            for: expected,
            first: first,
            afterSettle: settled,
            requiredRefusalProved: report.refusedRequiredOrder(in: Set(expected.tableOrder.joined().map(ItemKey.init)))
        )
    }

    private static func readOnce() async -> Read? {
        guard let read = BarObservation.liveSource() else { return nil }
        return await boundedRead(read)
    }

    private func stillOnDisplay(_ original: CGDirectDisplayID) -> Bool {
        !Task.isCancelled && CGMainDisplayID() == original && appState.profileManager.place() == expectedPlace
    }

    typealias Read = (MenuBarSnapshot?, PositionTable?)

    /// A hung AX read can finish later. Only its bounded observation can inform the current apply.
    static func boundedRead(_ read: @escaping @Sendable () async -> Read, timeout: Duration = .milliseconds(900)) async -> Read? {
        let (results, answer) = AsyncStream<Read?>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let reader = Task.detached {
            answer.yield(await read())
            answer.finish()
        }
        let deadline = Task {
            try? await Task.sleep(for: timeout)
            answer.finish()
        }
        defer {
            reader.cancel()
            deadline.cancel()
            answer.finish()
        }
        var iterator = results.makeAsyncIterator()
        return await iterator.next() ?? nil
    }

    func observations(
        from input: Read?, display: CGDirectDisplayID, controller: RebrabSectionController, report: LayoutApplyReport
    ) -> (ProfileLayoutVerification.Expected, ProfileLayoutVerification.Sample)? {
        // Read while the lane is held, so no app is asked whether it is in full screen (item 6). A hidden bar the cache
        // can't tell about reads empty or Clock-only below, which is unknown too.
        guard case let (snapshot?, table?)? = input, snapshot.isSettled, table[.clock] != nil,
              HiddenBarGate.isBarDrawnWithoutAsking(.shared) != false
        else { return nil }
        let items = appState.itemManager.itemCache.managedItems
        let drawn = ItemResolver.resolve(snapshot, table: table)
        let painted = drawn.visibleLeftToRight
        // A reflow may report only the Clock even while the bar is meant to be drawn.
        guard painted.contains(where: { $0.item.kind == .statusItem || $0.key != .clock }) else { return nil }
        let byIdentifier = Dictionary(items.map { ($0.canonicalIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        var limits = Set(report.orderExclusions.map { limit(for: $0.limit) })
        let keys = Self.pairedKeys(for: byIdentifier, snapshot: snapshot, table: table, bar: drawn)
        let rows = comparableOrder(
            items: byIdentifier,
            paired: keys,
            drawn: drawn,
            controller: controller,
            report: report,
            limits: &limits
        )
        let expectedSections = sections.mapValues(\.rawValue)
        let currentPlan = controller.currentPlan()
        let overflowed = Self.overflowedOwners(in: drawn)
        let hiding = hidingExpected(from: byIdentifier, plan: currentPlan, controller: controller, overflowedOwners: overflowed, limits: &limits)
        let drawnOwners = Set(painted.compactMap { $0.item.bundleID })
        let expected = ProfileLayoutVerification.Expected(
            displayID: display,
            sections: expectedSections,
            tableOrder: rows.table,
            drawnOrder: rows.drawn,
            hiddenOwners: hiding,
            limits: limits,
            recordedOrder: Dictionary(uniqueKeysWithValues: order.map { ($0.key.rawValue, $0.value) })
        )
        let sample = ProfileLayoutVerification.Sample(
            displayID: display,
            steady: true,
            sections: Dictionary(uniqueKeysWithValues: sections.keys.map { ($0, controller.section(for: $0).rawValue) }),
            positions: table.raw.compactMapValues(\.number),
            drawnItems: painted.filter(\.isUnambiguous).compactMap { $0.key?.rawValue },
            hiddenOwners: Dictionary(uniqueKeysWithValues: hiding.keys.map { ($0, !drawnOwners.contains($0)) }),
            recordedOrder: Dictionary(uniqueKeysWithValues: order.map { section, ids in
                let named = Set(ids)
                return (section.rawValue, controller.record.members(of: section).filter(named.contains))
            }),
            hidingPlanCoversAttempt: controller.hidingPlanIsInForce(currentPlan)
        )
        return (expected, sample)
    }

    static func pairedKeys(
        for items: [String: MenuBarItem],
        snapshot: MenuBarSnapshot,
        table: PositionTable,
        bar: ResolvedBar,
        store: MechanismPositionStore = MechanismPositionStore(mechanism: .shared)
    ) -> [String: ItemKey] {
        let peers = Array(items.values)
        return items.compactMapValues { store.resolve($0, in: table, peers: peers, forWriting: false, snapshot: snapshot, bar: bar) }
    }

    func comparableOrder(
        items byIdentifier: [String: MenuBarItem],
        paired: [String: ItemKey],
        drawn: ResolvedBar,
        controller: RebrabSectionController,
        report: LayoutApplyReport,
        limits: inout Set<ProfileApplyResult.Limit>
    ) -> (table: [[String]], drawn: [[String]]) {
        var keysForSections: [[String]] = []
        var drawnOrder: [[String]] = []
        // A withdrawn gap has no order-table seat. Its section and slot are checked in recordedOrder.
        let manager = appState.spacerManager
        let displayed = manager.displayedIDs
        let withdrawn = Set(manager.spacers.filter { !displayed.contains($0.id) }.map(\.identifier))

        for (section, list) in order where !list.isEmpty {
            if report.orderExclusions.contains(where: { $0.scope == .section(section) }) { continue }
            if section == .visible, appState.itemManager.arrangementIsManual {
                limits.insert(.manualVisible)
                continue
            }
            if section != .visible, !HidingPlan.concealedSections(revealed: controller.revealedSection).contains(section) {
                limits.insert(.shownSection)
                continue
            }
            var keys: [String] = []
            for identifier in list where !withdrawn.contains(identifier) {
                guard let item = byIdentifier[identifier],
                      let key = paired[identifier]
                else {
                    limits.insert(.closedOrUnpairable)
                    continue
                }
                if let restriction = restriction(for: item, key: key, in: drawn, controller: controller, report: report) {
                    limits.insert(restriction)
                    continue
                }
                keys.append(key.rawValue)
            }
            guard keys.count > 1 else {
                if section != .visible, !Set(list).isSubset(of: withdrawn) { limits.insert(.tooFewComparableItems) }
                continue
            }
            keysForSections.append(keys)
            if section == .visible { drawnOrder.append(keys) }
        }

        return (keysForSections, drawnOrder)
    }

    private func restriction(
        for item: MenuBarItem, key: ItemKey, in bar: ResolvedBar, controller: RebrabSectionController, report: LayoutApplyReport
    ) -> ProfileApplyResult.Limit? {
        if let exclusion = report.orderExclusions.first(where: {
            $0.scope == .identifier(item.canonicalIdentifier) || $0.scope == .key(key)
        }) { return limit(for: exclusion.limit) }
        if !TestingWriteScope.allowsKey(key.rawValue, scope: TestingWriteScope.locations, ownLocation: TestingWriteScope.ownLocation) {
            return .testingWriteScope
        }
        if controller.overflowHiddenIdentifiers.contains(item.canonicalIdentifier) { return .rebrabOverflow }
        if bar.item(for: key)?.region == .overflow { return .macOSOverflow }
        if item.tag.isLayoutAnchoredSystemItem { return .anchoredOrUnlistedAppleItem }
        if !item.isMovable { return .ungovernedOrSwitchedOff }
        return nil
    }
}

extension ProfileLayoutLiveVerification {
    /// Owners macOS draws only in its overflow. Not being painted proves neither a show nor a hide for them; an owner with
    /// any item painted is still evidence either way.
    static func overflowedOwners(in bar: ResolvedBar) -> Set<String> {
        let painted = Set(bar.visibleLeftToRight.compactMap(\.item.bundleID))
        return Set(bar.items.lazy.filter { $0.region == .overflow }.compactMap(\.item.bundleID)).subtracting(painted)
    }

    func hidingExpected(
        from items: [String: MenuBarItem],
        plan: HidingPlan,
        controller: RebrabSectionController,
        overflowedOwners: Set<String>,
        limits: inout Set<ProfileApplyResult.Limit>
    ) -> [String: Bool] {
        var expected: [String: Bool] = [:]
        for (identifier, section) in sections {
            guard let item = items[identifier], let owner = item.tag.namespace.bundleIdentifier else { continue }
            if ThawMenuBarIdentity.owns(bundleIdentifier: owner) || item.tag.isLayoutAnchoredSystemItem { continue }
            if section != .visible, !TestingWriteScope.allowsApp(
                owner,
                executableName: item.sourceApplication?.executableURL?.lastPathComponent,
                scope: TestingWriteScope.locations
            ) {
                limits.insert(.testingWriteScope)
            } else if let limit = visibilityLimit(for: owner, controller: controller) {
                limits.insert(limit)
            } else if controller.presentingBundleIDs.contains(owner) || controller.isClockBridgeShowingBar() {
                limits.insert(.presentationOrRevealLock)
            } else if section != .visible, !HidingPlan.concealedSections(revealed: controller.revealedSection).contains(section) {
                limits.insert(.shownSection)
            } else if plan.splitApps.contains(owner) {
                limits.insert(.appSiblingsHideTogether)
            } else if overflowedOwners.contains(owner) {
                // Unpainted only because macOS overflowed it: unknown in either direction, never failed (ruling on Opus B1).
                limits.insert(.macOSOverflow)
            } else if controller.overflowHiddenIdentifiers.contains(identifier) {
                limits.insert(.rebrabOverflow)
            } else {
                expected[owner] = section != .visible
            }
        }
        return expected
    }

    private func visibilityLimit(for owner: String, controller: RebrabSectionController) -> ProfileApplyResult.Limit? {
        if controller.hider.isPerApp, AppleMenuItems.isSharedHost(owner) {
            // Another icon of the same host may still be drawn. Neither its presence nor
            // its absence verifies the particular switch that this profile assigned.
            return .anchoredOrUnlistedAppleItem
        }
        if controller.appsWithoutSystemSwitch.contains(owner) || controller.appsChangedInSystemSettings.contains(owner) {
            return .perAppExclusion
        }
        return nil
    }

    private func limit(for policy: OrderPolicyLimit) -> ProfileApplyResult.Limit {
        switch policy {
        case .manualVisible: .manualVisible
        case .macOSOverflow: .macOSOverflow
        case .unlistedAppleItem: .anchoredOrUnlistedAppleItem
        case .testingWriteScope: .testingWriteScope
        case .tooFewComparableItems: .tooFewComparableItems
        case .unorderableOrUnpairableItem: .closedOrUnpairable
        case .presentationOrRevealHold: .presentationOrRevealLock
        }
    }
}
