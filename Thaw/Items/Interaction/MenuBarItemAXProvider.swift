//
//  MenuBarItemAXProvider.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Cocoa
import MenuBarModel
import os.lock
import ThawAXCore

/// Enumerates menu bar items through the Accessibility tree.
///
/// On macOS 27 the CGS window list returns only the backdrop and the
/// MenuBarAgent XPC interface needs private entitlements, so AX is all that is left.
///
/// Each app publishes its items under its own AXExtrasMenuBar, so the
/// publisher is the owner; system items come from MenuBarAgent. Read-only.
nonisolated enum MenuBarItemAXProvider {
    private static let diagLog = DiagLog(category: "MenuBarItemAXProvider")

    /// Floor for maxItemHeight(menuBarHeight:), above any standard bar.
    private static let minimumItemHeightCeiling: CGFloat = 40

    /// The tallest an extras-bar child may be and still count as a status item;
    /// taller children are popovers or panels. Apple's modules report the full
    /// bar height, which passes 40 pt on a notched bar at high scaled resolutions.
    ///
    /// - Parameter menuBarHeight: The tallest known menu bar, if any.
    static func maxItemHeight(menuBarHeight: CGFloat?) -> CGFloat {
        max(minimumItemHeightCeiling, (menuBarHeight ?? 0).rounded(.up) + 1)
    }

    /// Discovery and capture must skip the same frames to keep Item-N numbering aligned.
    static func itemFrame(_ reported: CGRect?, maximumHeight: CGFloat) -> CGRect? {
        guard let reported else { return nil }
        return AXPrimitives.itemFrame(reported, maximumHeight: maximumHeight)
    }

    /// Whether an AX-reported item frame lies on the given display.
    ///
    /// For locating a known item's seat, not for narrowing the inventory:
    /// macOS 27 mirrors one status-item set on every bar. Uses the midpoint
    /// so a straddling item goes to the display it mostly occupies.
    static func frame(_ frame: CGRect, isWithin displayBounds: CGRect) -> Bool {
        AXPrimitives.frame(frame, isWithin: displayBounds)
    }

    /// Returns the menu bar items for the given display by walking the
    /// Accessibility tree of every running application.
    ///
    /// - Parameters:
    ///   - display: A display to filter to, or nil for all displays.
    ///   - option: Accepted for parity with the CGS path; AX only reports
    ///     on-screen items anyway.
    static func menuBarItems(
        on display: CGDirectDisplayID? = nil,
        option: MenuBarItem.ListOption
    ) -> [MenuBarItem] {
        enumerateMenuBarItems(on: display, option: option, deadline: nil).items
    }

    /// Restores identities a transition walk left unnamed before the items
    /// leave the provider.
    ///
    /// Every consumer must see the same identities, or the position store
    /// resolves a positional name like Item-3 against an unrelated row.
    /// See MenuBarAgentIdentityReconciler.
    private static func restoredIdentities(_ items: [MenuBarItem]) -> [MenuBarItem] {
        adoptingSavedIdentities(MenuBarAgentIdentityReconciler.reconciling(items).items)
    }

    private static func restoredIdentities(_ snapshot: InventorySnapshot) -> InventorySnapshot {
        InventorySnapshot(
            items: restoredIdentities(snapshot.items),
            freshItems: restoredIdentities(snapshot.freshItems),
            completed: snapshot.completed,
            knownInventory: snapshot.knownInventory,
            hasFreshMoveInventory: snapshot.hasFreshMoveInventory,
            hasFreshOwnerInventory: snapshot.hasFreshOwnerInventory
        )
    }

    /// menuBarItems(on:option:) with an optional wall-clock ceiling.
    ///
    /// Each message is capped at 0.25 s but the walk is not, so one slow app
    /// can hold the caller (and on main, all mouse input) for seconds.
    /// deadline is checked between apps and children; an in-flight message
    /// still runs to completion.
    ///
    /// - Returns: the items, and whether the walk completed. A truncated walk
    ///   does not prove items gone, so callers must not read it as departures.
    static func enumerateMenuBarItems(
        on display: CGDirectDisplayID? = nil,
        option _: MenuBarItem.ListOption,
        deadline: ContinuousClock.Instant?
    ) -> (items: [MenuBarItem], completed: Bool) {
        guard AXHelpers.isProcessTrusted() else {
            diagLog.warning("menuBarItems: accessibility permission missing; cannot enumerate")
            return ([], false)
        }

        let ourBundleID = Bundle.main.bundleIdentifier
        let formerHosts = UnseenMenuBarHosts.formerHosts()
        var raw: [RawItem] = []
        var isOutOfTime: Bool {
            guard let deadline else { return false }
            return ContinuousClock.now >= deadline
        }

        let runningApps = NSWorkspace.shared.runningApplications
        let drawnOwners = drawnBar.reading(since: .now - drawnReadAge)?.entries?.map(\.ownerPID) ?? []
        let alwaysRead = controlPIDs(among: runningApps, ourBundleID: ourBundleID).union(drawnOwners)
        for runningApp in runningApps {
            if isOutOfTime {
                diagLog.warning(
                    "menuBarItems: walk exceeded its budget before \(runningApp.bundleIdentifier ?? "(unnamed)"); returning incomplete"
                )
                return (restoredIdentities(assemble(raw)), false)
            }
            let appBundleID = runningApp.bundleIdentifier ?? runningApp.localizedName ?? "(pid \(runningApp.processIdentifier))"
            if skipsKnownEmptyApp(runningApp, appBundleID: appBundleID, alwaysRead: alwaysRead, formerHosts: formerHosts) {
                continue
            }
            let collected = collectApp(
                runningApp: runningApp,
                appBundleID: appBundleID,
                display: display,
                displayBounds: nil,
                ourBundleID: ourBundleID,
                formerHosts: formerHosts,
                isOutOfTime: { isOutOfTime }
            )
            raw += collected.raw
            guard collected.completed else {
                diagLog.warning("menuBarItems: walk exceeded its budget inside \(appBundleID); returning incomplete")
                return (restoredIdentities(assemble(raw)), false)
            }
        }

        let items = assemble(raw)
        diagLog.debug("menuBarItems: enumerated \(items.count) items via AX (display=\(display.map { "\($0)" } ?? "all"))")
        return (restoredIdentities(items), true)
    }

    /// Owners that missed their per-app deadline. Cooldowns expire, so an app
    /// slow once in a launch storm is not banished; see SlowResponderLedger.
    static let slowResponders = OSAllocatedUnfairLock(
        initialState: SlowResponderLedger()
    )

    /// Owners whose Accessibility answer is late right now. New-item placement
    /// holds their arrivals until they answer on time.
    static func lateOwners() -> Set<pid_t> {
        slowResponders.withLock { $0.lateOwners() }
    }

    static let perAppWalkBudget = Duration.milliseconds(400)

    /// The concurrent walk with a per-app deadline, so one slow app cannot eat
    /// the budget every pass and leave "Loading menu bar items" stuck.
    ///
    /// Each read takes a slot and runs on a thread of its own (walkJob). One
    /// that misses its budget is struck and keeps its slot until it returns;
    /// its late answer is merged by the next walk. An app with no slot before
    /// the walk's deadline isn't asked: it keeps its items, and is excused
    /// like a slow one unless it's required.
    ///
    /// - Parameter interactive: Whether a move, a click or an appearance read
    ///   asked for the walk, so its required owners may take a reserved slot.
    static func enumerateMenuBarItemsResilient(
        state previousState: MenuBarScanState<RawItem>,
        scope: MenuBarScanScope,
        priorityPIDs: Set<pid_t>,
        interactive: Bool = false,
        reader: WalkReader = WalkReader()
    ) async -> (snapshot: InventorySnapshot, state: MenuBarScanState<RawItem>) {
        guard reader.isTrusted() else {
            diagLog.warning("menuBarItems: accessibility permission missing; cannot enumerate")
            return (.unavailable, MenuBarScanState())
        }

        let ourBundleID = Bundle.main.bundleIdentifier
        // Read once per walk: the walk asks about nearly every app that answers empty.
        let formerHosts = UnseenMenuBarHosts.formerHosts()
        let runningApps = reader.runningApps()
        let appsByPID = Dictionary(runningApps.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        let controlPIDs = controlPIDs(among: runningApps, ourBundleID: ourBundleID)
        var state = previousState
        let requiredOwners = controlPIDs.union(priorityPIDs)
        let pass = state.begin(
            owners: runningApps.map(\.processIdentifier),
            priorityOwners: requiredOwners,
            deferredOwners: backgroundOnlyPIDs(among: runningApps),
            scope: scope
        )
        // A chronically slow app must not refuse every move, so slow and
        // not-asked owners are excused from move geometry unless the move names them.
        var tally = WalkTally()
        slowResponders.withLock { $0.retain(runningOwners: Set(appsByPID.keys)) }
        reader.absences.withLock { $0.retain(running: Set(appsByPID.keys)) }
        mergeLateAnswers(into: &state)
        // Scale the discovery ceiling with the process count so a walk on a
        // process-heavy machine is not cut off mid-pass; the 1.5 s floor
        // bounds small tables and the per-app deadline caps any one slow app.
        let globalBudget = max(
            reader.minimumBudget,
            Duration.milliseconds(15) * pass.owners.count
        )
        let walkStart = ContinuousClock.now
        let globalDeadline = walkStart + globalBudget
        let drawnOnlyCandidates = drawnOnly.candidates(
            drawn: drawnBar.reading(since: walkStart - drawnReadAge)?.entries
        ).subtracting(controlPIDs)
        let alwaysRead = requiredOwners.union(drawnOnlyCandidates)
        // Discovery probes every app; a move refreshes selected owners. The
        // counters tell one slow app from sheer app count in the log.
        defer {
            let elapsed = ContinuousClock.now - walkStart
            diagLog.info(
                """
                menuBarItems: \(scope.walkLabel) walk \
                \(tally.truncated ? "TRUNCATED" : "completed") in \(elapsed), \
                probed \(tally.appsProbed)/\(pass.owners.count) selected / \(runningApps.count) running app(s), \
                \(tally.notAsked.count) not started (no read slot), \
                left out \(tally.appsLeftOut) known to have no extras menu bar, \
                \(tally.appsWithExtrasBar) had an extras menu bar, budget \(globalBudget)
                """
            )
        }

        await BoundedWalk.run(pass.owners, limit: Self.walkConcurrency) { ownerPID -> BoundedWalkStep<ProbeOutcome> in
            guard !Task.isCancelled else {
                tally.truncated = true
                return .stop
            }
            if ContinuousClock.now >= globalDeadline {
                noteBudgetExhausted(globalBudget, tally: tally, selected: pass.owners.count)
                tally.truncated = true
                return .stop
            }
            guard let runningApp = appsByPID[ownerPID] else { return .skip }
            let app = WalkApp(
                running: runningApp,
                bundleID: runningApp.bundleIdentifier ?? runningApp.localizedName ?? "(pid \(ownerPID))",
                ourBundleID: ourBundleID,
                formerHosts: formerHosts
            )
            if skipsKnownEmptyApp(runningApp, appBundleID: app.bundleID, alwaysRead: alwaysRead, formerHosts: formerHosts, absences: reader.absences) {
                tally.appsLeftOut += 1
                state.didAttempt(owner: ownerPID, generation: pass.generation)
                state.record([], owner: ownerPID, generation: pass.generation)
                return .skip
            }
            if skipsSlowOwner(ownerPID, appBundleID: app.bundleID) {
                // Not observed, so the walk is incomplete; a complete-but-short
                // answer would read its icon as departed until the cooldown ends.
                tally.truncated = true
                tally.slowOwners[ownerPID] = app.bundleID
                return .skip
            }
            // AppKit answers reads of Thaw's own elements in-process and is not
            // thread-safe. In-process answers cannot hang, so no deadline or slot applies.
            if AXPrimitives.isOwnProcess(ownerPID) {
                let own = await MainActor.run { reader.read(runningApp, app.bundleID, ourBundleID, formerHosts) { false } }
                let outcome = ProbeOutcome.answered(owner: ownerPID, appBundleID: app.bundleID, raw: own.raw)
                collect(outcome, into: &tally, state: &state, generation: pass.generation, waitsForDrawnRead: drawnOnlyCandidates)
                return .skip
            }
            let mayUseReserved = interactive && requiredOwners.contains(ownerPID)
            return .run { await walkJob(app, reader: reader, mayUseReserved: mayUseReserved, until: globalDeadline) }
        } collect: { outcome in
            collect(outcome, into: &tally, state: &state, generation: pass.generation, waitsForDrawnRead: drawnOnlyCandidates)
        }
        // A drawn read taken mid-change keeps an owner's last answer, so the pass is incomplete.
        tally.truncated = recordDrawnOnlyOwners(
            pending: tally.answeredEmpty.intersection(drawnOnlyCandidates),
            answeredEmpty: tally.answeredEmpty.subtracting(controlPIDs),
            context: (walkStart, appsByPID, controlPIDs),
            into: &state,
            generation: pass.generation
        ) || tally.truncated

        let (items, freshItems) = await assembledWithTableListed(state.observations, fresh: state.freshObservations(generation: pass.generation))
        diagLog.debug("menuBarItems: inventory=\(items.count), fresh=\(freshItems.count), truncated=\(tally.truncated)")
        // Slow and not-asked owners keep their items, with old geometry. A required owner is never excused, so one that
        // wasn't read leaves the pass incomplete.
        let skipped = Set(tally.slowOwners.keys).union(tally.notAsked.keys).subtracting(requiredOwners)
        let excused = skipped.union(state.excusableDeferredOwners(of: pass))
        let passCovered = !Task.isCancelled && state.isComplete(pass, excusing: excused)
        let hasFreshMoveInventory = passCovered && state.hasFreshKnownInventory(generation: pass.generation, excusing: excused)
        if hasFreshMoveInventory, !skipped.isEmpty {
            diagLog.info(
                "menuBarItems: move geometry excuses slow or not-asked owner(s) \(skipped.compactMap { tally.slowOwners[$0] ?? tally.notAsked[$0] }.sorted())"
            )
        }
        return (InventorySnapshot(
            items: items,
            freshItems: freshItems,
            completed: state.isComplete(generation: pass.generation),
            knownInventory: state.coverage(of: pass, skipped: skipped),
            hasFreshMoveInventory: hasFreshMoveInventory,
            hasFreshOwnerInventory: passCovered && state.hasFreshItemOwners(generation: pass.generation, excusing: excused)
        ), state)
    }

    /// This app's pids and MenuBarAgent's, whose items are controls rather than managed items.
    private static func controlPIDs(among runningApps: [NSRunningApplication], ourBundleID: String?) -> Set<pid_t> {
        Set(runningApps.filter {
            $0.bundleIdentifier == ourBundleID || $0.bundleIdentifier == SharedConstants.menuBarHostingBundleID
        }.map(\.processIdentifier))
    }

    /// The drawn-only items the helper process's walk adds besides raw, which it read without
    /// noting who answered empty. See DrawnOnlyItems.confirmedItems.
    static func confirmedDrawnOnlyItems(besides raw: [RawItem]) -> [RawItem] {
        guard drawnOnly.hasConfirmedOwners else { return [] }
        let runningApps = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
        let recent = drawnBar.reading(since: .now - drawnReadAge)
        return drawnOnly.confirmedItems(
            read: recent.map(\.entries) ?? drawnBar.read(),
            apps: Dictionary(runningApps.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { first, _ in first }),
            excluded: controlPIDs(among: runningApps, ourBundleID: Bundle.main.bundleIdentifier),
            axItems: raw
        )
    }

    /// How old a drawn read may be when the walk starts and still count as this pass's.
    private static let drawnReadAge = Duration.seconds(2)

    /// Records the owners whose empty answer waited on the drawn read, reusing the plan's read when
    /// it is recent. Subprocess walks add the confirmed owners through confirmedDrawnOnlyItems(besides:).
    ///
    /// - Returns: Whether a read taken mid-change left an owner's last answer in place.
    private static func recordDrawnOnlyOwners(
        pending: Set<pid_t>,
        answeredEmpty: Set<pid_t>,
        context: (walkStart: ContinuousClock.Instant, apps: [pid_t: NSRunningApplication], excluded: Set<pid_t>),
        into state: inout MenuBarScanState<RawItem>,
        generation: UInt64
    ) -> Bool {
        let recent = drawnBar.reading(since: context.walkStart - drawnReadAge)
        let answers = drawnOnly.answers(
            pending: pending,
            answeredEmpty: answeredEmpty,
            read: recent.map(\.entries) ?? (pending.isEmpty ? nil : drawnBar.read()),
            apps: context.apps,
            excluded: context.excluded,
            axItems: state.freshObservations(generation: generation)
        )
        for (owner, answer) in answers {
            if case let .record(items) = answer {
                state.record(items, owner: owner, generation: generation)
            }
        }
        return answers.values.contains(.keepPrior)
    }

    /// The per-app enumeration body shared by both walks. Returns the app's
    /// raw items; an app with no extras bar or no children contributes an
    /// empty array. completed is false when isOutOfTime stopped it between
    /// children, with the items read so far. failedLookup is how the
    /// extras-bar lookup failed, if it did; see isTimeout(_:).
    static func collectApp(
        runningApp: NSRunningApplication,
        appBundleID: String,
        display: CGDirectDisplayID?,
        displayBounds: CGRect?,
        ourBundleID: String?,
        formerHosts: Set<String>,
        isOutOfTime: () -> Bool
    ) -> (raw: [RawItem], completed: Bool, failedLookup: FailedLookup?) {
        guard let app = AXHelpers.application(for: runningApp) else {
            return ([], true, nil)
        }
        let lookup = extrasBar(of: app, runningApp: runningApp, appBundleID: appBundleID, ourBundleID: ourBundleID, formerHosts: formerHosts)
        guard let bar = lookup.bar else {
            return ([], true, lookup.failed)
        }
        let children = walkChildren(of: bar)
        guard !children.isEmpty else {
            logEmptyExtrasBarReadOnce(for: runningApp, appBundleID: appBundleID, result: .success, formerHosts: formerHosts)
            return ([], true, nil)
        }
        let isHost = runningApp.bundleIdentifier == SharedConstants.menuBarHostingBundleID
        var probedChildren: [String]? = isHost && Defaults.bool(forKey: .diagnosticRestrictionSceneProbes) ? [] : nil
        defer {
            if let probedChildren {
                diagLog.info("menuBarItems: MenuBarAgent children: " + probedChildren.joined(separator: " | "))
            }
        }

        let namespace = namespace(for: runningApp)
        let overflowControl: (elements: [AXElement], frames: [CGRect]) = namespace == .menuBarAgent
            ? nativeOverflowControlSignature(bar: bar, on: display)
            : ([], [])
        var fallbackIndex = 0
        var raw: [RawItem] = []
        let itemHeightCeiling = maxItemHeight(menuBarHeight: NSScreen.tallestCachedMenuBarHeight)

        for (childIndex, child) in children.enumerated() {
            guard !isOutOfTime() else { return (raw, false, nil) }
            let attributes = AXHelpers.menuBarChildAttributes(for: child, includingRole: namespace == .menuBarAgent)
            traceCaptureFrames(of: child, attributes: attributes, childIndex: childIndex, runningApp: runningApp, appBundleID: appBundleID)
            guard let frame = Self.itemFrame(attributes.frame, maximumHeight: itemHeightCeiling) else {
                continue
            }
            // Dormant: the live caller passes no bounds. Don't use it to narrow
            // the inventory; a frame's display is not an item attribute.
            let isOffDisplay = displayBounds.map { !Self.frame(frame, isWithin: $0) } ?? false
            if isOffDisplay || isNativeOverflowControl(child, frame: frame, role: attributes.role, namespace: namespace, signature: overflowControl) {
                continue
            }

            let ownerPID = AXHelpers.pid(for: child) ?? runningApp.processIdentifier
            let derived = Self.rawItem(
                for: attributes, namespace: namespace, frame: frame, ownerPID: ownerPID, fallbackIndex: &fallbackIndex
            )
            guard let item = derived.item else {
                diagLog.debug("menuBarItems: skipping native overflow control (title) title='\(derived.identityTitle)' frame=\(frame)")
                continue
            }
            probedChildren?.append("\(derived.identityTitle) frame=\(NSStringFromRect(frame)) ownerPID=\(ownerPID)")
            raw.append(item)
        }
        return (RetitledItemIdentities.resolve(raw), true, nil)
    }

    /// The native overflow chevron, by AXOverflowButton, by its AXButton role
    /// (not its localized title), or by the memo's last-seen frames.
    private static func isNativeOverflowControl(
        _ child: AXElement,
        frame: CGRect,
        role: String?,
        namespace: MenuBarItemTag.Namespace,
        signature: (elements: [AXElement], frames: [CGRect])
    ) -> Bool {
        let matches = signature.elements.contains(child)
            || namespace == .menuBarAgent && AXPrimitives.isMenuBarAgentOverflowRole(role)
            || signature.frames.contains(where: { Self.frame(frame, matches: $0) })
        if matches {
            diagLog.debug("menuBarItems: skipping native overflow control (structural) frame=\(frame)")
        }
        return matches
    }

    private static func traceCaptureFrames(
        of child: AXElement,
        attributes: AXHelpers.MenuBarChildAttributes,
        childIndex: Int,
        runningApp: NSRunningApplication,
        appBundleID: String
    ) {
        let identity = attributes.identifier?.nonEmpty
            ?? attributes.accessibilityDescription?.nonEmpty
            ?? "child-\(childIndex)"
        guard CaptureDiagnostics.shouldCompareFrame(ownerPID: runningApp.processIdentifier, identity: identity) else { return }
        child.setMessagingTimeout(AXPrimitives.defaultMessagingTimeout)
        let singleFrame = AXHelpers.frame(for: child)
        let descendantFrames = attributes.children.prefix(4).compactMap { descendant -> CGRect? in
            descendant.setMessagingTimeout(AXPrimitives.defaultMessagingTimeout)
            return AXHelpers.descendantAttributes(for: descendant).frame
        }
        diagLog.debug(
            "[CaptureFrameTrace] bundle=\(appBundleID) pid=\(runningApp.processIdentifier) child=\(childIndex) " +
                "identifier=\(attributes.identifier ?? "nil") " +
                "title=\(attributes.title ?? "nil") " +
                "description=\(attributes.accessibilityDescription ?? "nil") " +
                "batch=\(attributes.frame.map { NSStringFromRect($0) } ?? "nil") " +
                "single=\(singleFrame.map { NSStringFromRect($0) } ?? "nil") " +
                "descendants=\(descendantFrames.map { NSStringFromRect($0) })"
        )
    }

    /// Frames occupied by the native overflow controls on a display. They are
    /// excluded from the managed item list, but capture needs their geometry so
    /// stale item bounds cannot crop the chevrons as item thumbnails.
    static func nativeOverflowControlBounds(on display: CGDirectDisplayID) -> [CGRect] {
        // Cached-only: the AX tree walk on main froze the UI. The off-main variant below keeps the memo warm.
        guard case let .present(bounds) = nativeOverflowObservationCachedOnly(on: display) else {
            return []
        }
        return bounds
    }

    // MARK: - Concurrent entry points

    /// @concurrent counterparts of the sync walks, so a hung app never stalls
    /// the main actor. Not overloads: those would resolve by context, not intent.
    @concurrent
    static func menuBarItemsConcurrent(
        on display: CGDirectDisplayID? = nil,
        option _: MenuBarItem.ListOption,
        freshOnly: Bool = false,
        priorityPIDs: Set<pid_t> = []
    ) async -> [MenuBarItem] {
        // Out-of-process walk when enabled. The move/settle hot path calls
        // menuBarItemsForMoveConcurrent, which this does not touch.
        if let subprocessItems = await MenuBarAXSubprocess.items(displayID: display) {
            return restoredIdentities(subprocessItems)
        }
        let snapshot = await menuBarInventoryConcurrent(freshOnly: freshOnly, priorityPIDs: priorityPIDs)
        return freshOnly ? snapshot.freshItems : snapshot.items
        // display does not narrow the inventory: macOS 27 mirrors one
        // status-item set on every bar.
    }

    struct InventorySnapshot: Sendable {
        let items: [MenuBarItem]
        let freshItems: [MenuBarItem]
        let completed: Bool
        let knownInventory: InventoryCoverage
        let hasFreshMoveInventory: Bool
        /// Every requested owner and owner with items answered; apps never read, left to discovery, don't count.
        let hasFreshOwnerInventory: Bool

        static let unavailable = InventorySnapshot(
            items: [],
            freshItems: [],
            completed: false,
            knownInventory: .none,
            hasFreshMoveInventory: false,
            hasFreshOwnerInventory: false
        )
    }

    /// Fresh geometry for every known owner, including neighbours and controls.
    /// An incomplete pass must not prove adjacency or replace a saved order.
    @concurrent
    static func menuBarItemsForMoveConcurrent(priorityPIDs: Set<pid_t>) async -> [MenuBarItem]? {
        // Item owners first: re-probing every app whose empty answer has expired can spend the whole budget.
        for scope in [MenuBarScanScope.itemOwners, .knownOwners] {
            if let snapshot = await inventoryGate.snapshot(freshOnly: true, scope: scope, priorityOwners: priorityPIDs),
               snapshot.hasFreshMoveInventory
            {
                return restoredIdentities(snapshot).freshItems
            }
        }
        return nil
    }

    /// The bar as MenuBarAgent draws it, read off the main actor. Nil when unreadable or mid-change.
    @concurrent
    static func drawnBarConcurrent() async -> [MenuBarAgentWindow.Entry]? {
        drawnBar.read()
    }

    /// Re-reads the owners appearance already knows, skipping discovery's
    /// probes of expired empty apps.
    @concurrent
    static func menuBarItemsForAppearanceConcurrent(knownOwners: Set<pid_t>) async -> [MenuBarItem]? {
        guard let snapshot = await inventoryGate.snapshot(
            freshOnly: true, scope: .requestedOwners, priorityOwners: knownOwners
        ), snapshot.hasFreshOwnerInventory else { return nil }
        return restoredIdentities(snapshot).freshItems
    }

    /// Re-reads only the apps a click on an item names, for its frame now: fresh answers only. An app
    /// that didn't answer leaves its item out, and the click reads every app instead (ClickBoundsRead).
    @concurrent
    static func menuBarItemsForClickConcurrent(owners: Set<pid_t>) async -> [MenuBarItem]? {
        guard let snapshot = await inventoryGate.snapshot(
            freshOnly: true, scope: .requestedOwners, priorityOwners: owners
        ) else { return nil }
        return restoredIdentities(snapshot).freshItems
    }

    /// Re-reads the owners a thumbnail pass names. It runs every refresh tick,
    /// so it waits out a discovery walk in flight rather than cancelling it.
    @concurrent
    static func menuBarItemsForCaptureConcurrent(knownOwners: Set<pid_t>) async -> [MenuBarItem]? {
        guard let snapshot = await inventoryGate.snapshot(
            freshOnly: true, scope: .requestedOwners, priorityOwners: knownOwners, preemptsDiscovery: false
        ), snapshot.hasFreshOwnerInventory else { return nil }
        return restoredIdentities(snapshot).freshItems
    }

    @concurrent
    static func menuBarInventoryConcurrent(
        freshOnly: Bool = false,
        priorityPIDs: Set<pid_t> = []
    ) async -> InventorySnapshot {
        let plan = InventoryWalkPlan.make(
            requested: priorityPIDs,
            drawnOwners: drawnBar.read().map { Set($0.map(\.ownerPID)) },
            lastFullWalk: fullWalks.lastFullWalk
        )
        // A settled read waits out a full walk in flight. Cancelling it would put off the one read that checks the shortcut.
        guard let snapshot = await inventoryGate.snapshot(
            freshOnly: freshOnly,
            scope: plan.scope,
            priorityOwners: plan.priorityOwners,
            preemptsDiscovery: plan.scope == .discovery
        ) else { return .unavailable }
        if plan.scope == .discovery, snapshot.completed || snapshot.knownInventory.isFresh {
            fullWalks.noteFullWalk()
        }
        return restoredIdentities(snapshot)
    }

    /// See InventoryWalkPlan.
    private static let fullWalks = FullWalkLedger()

    /// The read of MenuBarAgent's window each plan is made from.
    private static let drawnBar = DrawnBarLedger()

    /// See DrawnOnlyItems.
    private static let drawnOnly = DrawnOnlyInventory()

    /// See nativeOverflowControlBounds(on:).
    @concurrent
    static func nativeOverflowControlBoundsConcurrent(
        on display: CGDirectDisplayID
    ) async -> [CGRect] {
        // Warms the memo for the main-thread reader. Must not call the sync
        // nativeOverflowControlBounds, which is cached-only and never walks.
        guard case let .present(bounds) = await OverflowWalkGate.shared.observation(on: display) else {
            return []
        }
        return bounds
    }

    /// See nativeOverflowObservation(on:).
    @concurrent
    static func nativeOverflowObservationConcurrent(
        on display: CGDirectDisplayID
    ) async -> NativeOverflowReading {
        await OverflowWalkGate.shared.observation(on: display)
    }

    /// Keeps one overflow walk in flight per display.
    ///
    /// Callers tend to miss the 250 ms memo together (capture and refresh wake
    /// on the same event), so a late caller waits on the walk in flight.
    ///
    /// Detached, so a cancelled waiter leaves only itself; others still get
    /// their answer.
    private actor OverflowWalkGate {
        static let shared = OverflowWalkGate()

        private var inFlight: [CGDirectDisplayID: Task<NativeOverflowReading, Never>] = [:]

        func observation(on display: CGDirectDisplayID) async -> NativeOverflowReading {
            if let existing = inFlight[display] {
                return await existing.value
            }
            // Detached tasks inherit no priority, so the first caller's is
            // passed explicitly; later waiters escalate by awaiting.
            let walk = Task.detached(priority: Task.currentPriority) {
                MenuBarItemAXProvider.nativeOverflowObservation(on: display)
            }
            inFlight[display] = walk
            let observation = await walk.value
            // Only the installer clears the slot, so a successor's walk is safe.
            inFlight[display] = nil
            return observation
        }
    }

    /// One all-display inventory prevents simultaneous display/capture callers
    /// from walking every application independently. Display filtering happens
    /// after assembly, so retained observations never leak across scan scopes.
    private static let inventoryGate = MenuBarInventoryScanGate<RawItem, InventorySnapshot> { state, scope, priorityOwners, interactive in
        await enumerateMenuBarItemsResilient(state: state, scope: scope, priorityPIDs: priorityOwners, interactive: interactive)
    }

    /// Distinguishes a trustworthy absence from an AX/MenuBarAgent read that could not be completed. Runtime monitoring
    /// must not interpret a missing permission or transient agent restart as overflow disappearing.
    /// A recent answer from the tree walk, per display.
    struct OverflowObservationMemo {
        var observation: NativeOverflowReading
        var readAt: ContinuousClock.Instant
        /// The chevron-sweep generation the walk began in (`currentChevronGeneration`).
        var generation = 0
    }

    /// Reached from detached tasks, so a lock rather than actor isolation.
    static let overflowObservationMemo = OSAllocatedUnfairLock(
        initialState: [CGDirectDisplayID: OverflowObservationMemo]()
    )

    /// How long a tree walk's answer is reused; callers ask up to four times a second and the chevron does not move that fast.
    static let overflowObservationLifetime = Duration.milliseconds(250)

    /// The memoized sync walk, for off-main one-offs like a diagnostic dump.
    /// Everything else uses nativeOverflowObservationConcurrent(on:).
    static func nativeOverflowObservation(on display: CGDirectDisplayID) -> NativeOverflowReading {
        let now = ContinuousClock.now
        let generation = currentChevronGeneration
        if let reused = reusableObservation(on: display, at: now, generation: generation) { return reused }
        let observation = nativeOverflowObservationUncached(on: display)
        recordObservation(observation, on: display, readAt: now, generation: generation)
        return observation
    }

    /// Main-thread reader: the last memoized answer, even stale, or .absent when cold. Never walks; on main the walk
    /// can take seconds and freeze the UI. Off-main callers keep the memo warm.
    static func nativeOverflowObservationCachedOnly(on display: CGDirectDisplayID) -> NativeOverflowReading {
        overflowObservationMemo.withLock { $0[display]?.observation } ?? .absent
    }

    /// Every overflow control frame the memo currently holds for display, or for all displays when none is given.
    /// Memo-only, like nativeOverflowObservationCachedOnly(on:), and for the same reason.
    static func nativeOverflowControlFramesCachedOnly(on display: CGDirectDisplayID?) -> [CGRect] {
        overflowObservationMemo.withLock { memo in
            let observations: [NativeOverflowReading] = if let display {
                [memo[display]?.observation].compactMap(\.self)
            } else {
                memo.values.map(\.observation)
            }
            return observations.flatMap { observation -> [CGRect] in
                guard case let .present(frames) = observation else { return [] }
                return frames
            }
        }
    }

    /// The tree walk itself; see nativeOverflowObservation(on:) for the memo.
    private static func nativeOverflowObservationUncached(on display: CGDirectDisplayID) -> NativeOverflowReading {
        let generation = currentChevronGeneration
        guard AXHelpers.isProcessTrusted(),
              let bar = AXHelpers.menuBarAgentExtrasBar()
        else {
            return .unavailable
        }

        let displayBounds = CGDisplayBounds(display)
        guard let children = AXHelpers.childrenIfAvailable(for: bar) else { return .unavailable }
        let descendants = children.flatMap { child -> [AXElement] in
            let childDescendants = AXHelpers.childrenIfAvailable(for: child) ?? []
            return [child] + childDescendants
        }
        var attributeReadFailed = false
        let attributedControls = ([bar] + children).compactMap { element -> AXElement? in
            guard let supportsOverflowButton = AXHelpers.supportsOverflowButton(element) else {
                attributeReadFailed = true
                return nil
            }
            guard supportsOverflowButton else { return nil }
            guard let button = AXHelpers.overflowButton(for: element) else {
                attributeReadFailed = true
                return nil
            }
            return button
        }
        let labeledControls = descendants.filter { element in
            let identifier = AXHelpers.identifier(for: element)?.nonEmpty
            let accessibilityDescription = AXHelpers.description(for: element)?.nonEmpty
            let displayTitle = AXHelpers.title(for: element)?.nonEmpty
                ?? accessibilityDescription
                ?? identifier
                ?? ""
            let stableTitle = identityTitle(
                namespace: .menuBarAgent,
                identifier: identifier,
                accessibilityDescription: accessibilityDescription,
                displayTitle: displayTitle
            )
            return isNativeOverflowChevronPlaceholder(
                namespace: .menuBarAgent,
                identityTitle: stableTitle,
                displayTitle: displayTitle
            )
        }

        var seenFrames = Set<CGRect>()
        let frames: [CGRect] = (attributedControls + AXHelpers.overflowButtons(among: children) + labeledControls).compactMap { control -> CGRect? in
            guard let frame = AXHelpers.frame(for: control),
                  !frame.isNull,
                  !frame.isEmpty,
                  displayBounds.contains(frame.center),
                  seenFrames.insert(frame).inserted
            else {
                return nil
            }
            return frame
        }
        // The walk finds only AXOverflowButton; the notchless macOS 27
        // indicator is a composited AXImage outside the extras bar. Fall back
        // to the shared strip hit-test so the cover sees the same answer.
        let (mergedFrames, hitTestGaveUp) = chevronFrames(
            walkFrames: frames,
            on: display,
            displayBounds: displayBounds,
            generation: generation,
            attributeReadFailed: attributeReadFailed,
            unframedControlCount: (attributedControls + labeledControls).count
        )

        if mergedFrames.isEmpty {
            // A partial sweep must not report .absent, or the reducer retires
            // the overflow state on a busy bar.
            guard !hitTestGaveUp else { return .unavailable }
            if attributeReadFailed || !(attributedControls + labeledControls).isEmpty {
                return .unavailable
            }
            return .absent
        }
        return .present(mergedFrames)
    }

    // MARK: - Assembly

    /// A pre-tag item collected from the AX walk.
    ///
    /// Internal plain data so assemble is testable with fixtures.
    struct RawItem: Equatable {
        let namespace: MenuBarItemTag.Namespace
        let identityTitle: String
        let displayTitle: String
        let bounds: CGRect
        let ownerPID: pid_t
    }

    /// Builds the final MenuBarItem list: assigns stable instance indices to
    /// items that share a (namespace, title) key, synthesizes window IDs, and
    /// sorts left-to-right by position.
    static func assemble(_ raw: [RawItem]) -> [MenuBarItem] {
        // Sort by x so instance indices are positional and stable.
        let sorted = raw.sorted { $0.bounds.minX < $1.bounds.minX }

        // macOS 27 vends third-party items twice (app and MenuBarAgent), which
        // would render as two tiles. Drop the agent copy at the same position.
        let deduped = dropDuplicateMenuBarAgentRevends(sorted)

        var indexByKey: [String: Int] = [:]
        var items: [MenuBarItem] = []
        items.reserveCapacity(deduped.count)

        for entry in deduped {
            if isNativeOverflowChevronPlaceholder(
                namespace: entry.namespace,
                identityTitle: entry.identityTitle,
                displayTitle: entry.displayTitle
            ) {
                diagLog.debug("assemble: skipping native overflow control title='\(entry.identityTitle)' frame=\(entry.bounds)")
                continue
            }

            let key = "\(entry.namespace):\(entry.identityTitle)"
            let instanceIndex = indexByKey[key, default: 0]
            indexByKey[key] = instanceIndex + 1

            let windowID = syntheticWindowID(namespace: entry.namespace, title: entry.identityTitle, instanceIndex: instanceIndex)
            let tag = MenuBarItemTag(
                namespace: entry.namespace,
                title: entry.identityTitle,
                windowID: windowID,
                instanceIndex: instanceIndex
            )
            items.append(
                MenuBarItem(
                    tag: tag,
                    windowID: windowID,
                    ownerPID: entry.ownerPID,
                    // Attribution is direct under AX: owner == source.
                    sourcePID: entry.ownerPID,
                    bounds: entry.bounds,
                    title: entry.displayTitle,
                    isOnScreen: true
                )
            )
        }
        return items
    }

    // MARK: - Identity derivation

    /// Maps a running application to the namespace used for its items.
    static func namespace(forBundleIdentifier bundleID: String?, localizedName: String? = nil) -> MenuBarItemTag.Namespace {
        guard let bundleID else {
            return .optional(localizedName)
        }
        switch bundleID {
        case SharedConstants.menuBarHostingBundleID:
            return .menuBarAgent
        case _ where ThawMenuBarIdentity.owns(bundleIdentifier: bundleID):
            return .thaw
        default:
            return .string(bundleID)
        }
    }

    /// The identifier and description an item publishes one level down, on
    /// its button or menu, for an item that did not publish them on itself.
    /// The descendants are read into values first: a lazy chain would repeat
    /// live reads, which can change between two passes and trap.
    static func descendantIdentity(
        of attributes: AXHelpers.MenuBarChildAttributes,
        directIdentifier: String?,
        directDescription: String?
    ) -> (identifier: String?, description: String?) {
        let needsIdentifier = stableAXIdentifier(directIdentifier) == nil
        let needsDescription = directDescription == nil
        guard needsIdentifier || needsDescription else { return (nil, nil) }
        let found = AXItemLabels.childLabels(in: attributes.children.map { AXHelpers.descendantAttributes(for: $0) })
        return (needsIdentifier ? found.identifier : nil, needsDescription ? found.description : nil)
    }

    /// The identifier when it is one worth keying identity on.
    ///
    /// AppKit's _NS:<number> placeholders change every launch and would orphan
    /// the persisted entry, so they return nil and callers fall back.
    static func stableAXIdentifier(_ identifier: String?) -> String? {
        guard let identifier, !identifier.isEmpty else { return nil }
        guard isStableAXIdentifier(identifier) else { return nil }
        return identifier
    }

    /// Resolve named SystemUIServer extras before the default derivation.
    /// A missing label remains generic even if a saved assignment names an extra.
    static func resolvedIdentityTitle(
        namespace: MenuBarItemTag.Namespace,
        identifier: String?,
        accessibilityDescription: String?,
        axTitle: String?,
        displayTitle: String
    ) -> String {
        MenuBarItemTag.legacySystemUIServerIdentity(
            namespace: namespace,
            identifier: identifier,
            accessibilityDescription: accessibilityDescription,
            axTitle: axTitle
        ) ?? identityTitle(
            namespace: namespace,
            identifier: identifier,
            accessibilityDescription: accessibilityDescription,
            displayTitle: displayTitle
        )
    }

    /// Chooses the stable tag title apart from the displayed text, so live
    /// metric or clock titles do not mint a new identity every refresh.
    static func identityTitle(
        namespace: MenuBarItemTag.Namespace,
        identifier: String?,
        accessibilityDescription: String?,
        displayTitle: String
    ) -> String {
        // Control Center controls end in an instance UUID re-minted on every
        // placement; drop it so identity survives a remove and re-add.
        if namespace == .menuBarAgent,
           let identifier = identifier?.nonEmpty,
           let stableIdentity = ChronoControlIdentity.stableIdentity(forAXIdentifier: identifier)
        {
            return stableIdentity
        }

        // For apps with stable titles AXIdentifier is stable by convention;
        // return raw.
        guard let bundleID = namespace.bundleIdentifier,
              MenuBarItemTag.hasCanonicalizableTitles(bundleID)
        else {
            return identifier?.nonEmpty ?? displayTitle
        }

        // These apps may carry the live value in AXIdentifier, AXDescription or
        // AXTitle depending on the version, so normalize whichever attribute is
        // present rather than trusting the identifier alone.
        //
        // Canonicalized here too because assemble(_:) groups by this title;
        // a raw one would mint a fresh identity every tick.
        let candidate = identifier?.nonEmpty
            ?? accessibilityDescription?.nonEmpty
            ?? displayTitle
        return MenuBarItemTag.canonicalTitle(namespace: namespace, title: candidate)
    }

    /// macOS 27 can publish native menu-bar overflow chevrons as AX extras
    /// under MenuBarAgent. They are not real status items, and managing them
    /// makes the layout editor fill with < / << placeholders.
    ///
    /// Title-only, shared with the model; the structural pass in
    /// enumerateMenuBarItems runs first and ignores the localized title.
    static func isNativeOverflowChevronPlaceholder(
        namespace: MenuBarItemTag.Namespace,
        identityTitle: String,
        displayTitle: String
    ) -> Bool {
        guard namespace == .menuBarAgent else { return false }
        return MenuBarItemTag.isNativeOverflowControlTitle(identityTitle)
            || MenuBarItemTag.isNativeOverflowControlTitle(displayTitle)
    }

    /// Derives one extras-bar child's item for either walk, and advances the per-app fallback index.
    ///
    /// Identity is kept apart from the live title. Some apps publish it on the button, so the child is
    /// scanned one level down, only when needed. The owner is the process that published the child.
    private static func rawItem(
        for attributes: AXHelpers.MenuBarChildAttributes,
        namespace: MenuBarItemTag.Namespace,
        frame: CGRect,
        ownerPID: pid_t,
        fallbackIndex: inout Int
    ) -> (item: RawItem?, identityTitle: String) {
        let directIdentifier = attributes.identifier?.nonEmpty
        let directDescription = attributes.accessibilityDescription?.nonEmpty
        let (childIdentifier, childDescription) = descendantIdentity(
            of: attributes,
            directIdentifier: directIdentifier,
            directDescription: directDescription
        )
        let derived = rawItem(
            namespace: namespace,
            labels: AXItemLabels(
                identifier: directIdentifier,
                childIdentifier: childIdentifier,
                accessibilityDescription: directDescription,
                childDescription: childDescription,
                axTitle: attributes.title?.nonEmpty
            ),
            fallbackIndex: fallbackIndex,
            bounds: frame,
            ownerPID: ownerPID
        )
        fallbackIndex = derived.fallbackIndex
        return (derived.item, derived.identityTitle)
    }

    /// The per-child identity derivation shared by the in-process walk and the
    /// subprocess assembly.
    ///
    /// Returns the fallback index to carry to the next child, so untitled
    /// items keep the in-process walk's "Item-N" numbering.
    static func rawItem(
        namespace: MenuBarItemTag.Namespace,
        labels: AXItemLabels,
        fallbackIndex: Int,
        bounds: CGRect,
        ownerPID: pid_t
    ) -> (item: RawItem?, identityTitle: String, fallbackIndex: Int) {
        let (identifier, accessibilityDescription, axTitle) = labels.resolved
        let fallbackTitle = "Item-\(fallbackIndex)"
        let displayTitle = axTitle ?? accessibilityDescription ?? identifier ?? fallbackTitle
        let nextFallbackIndex = axTitle == nil && accessibilityDescription == nil && identifier == nil
            ? fallbackIndex + 1
            : fallbackIndex
        let identityTitle = resolvedIdentityTitle(
            namespace: namespace,
            identifier: identifier,
            accessibilityDescription: accessibilityDescription,
            axTitle: axTitle,
            displayTitle: displayTitle
        )
        guard !isNativeOverflowChevronPlaceholder(
            namespace: namespace,
            identityTitle: identityTitle,
            displayTitle: displayTitle
        ) else {
            return (nil, identityTitle, nextFallbackIndex)
        }
        return (
            RawItem(
                namespace: namespace,
                identityTitle: identityTitle,
                displayTitle: displayTitle,
                bounds: bounds,
                ownerPID: ownerPID
            ),
            identityTitle,
            nextFallbackIndex
        )
    }

    /// The overflow control's identity for one pass: the AXOverflowButton
    /// element plus the memo's overflow frames. Memo-only because this runs
    /// inside the 4 Hz live loop.
    static func nativeOverflowControlSignature(
        bar: AXElement,
        on display: CGDirectDisplayID?
    ) -> (elements: [AXElement], frames: [CGRect]) {
        var elements = [AXElement]()
        var frames = [CGRect]()
        if let button = AXHelpers.overflowButton(for: bar) {
            elements.append(button)
            if let frame = AXHelpers.frame(for: button), !frame.isNull, !frame.isEmpty {
                frames.append(frame)
            }
        }
        for frame in nativeOverflowControlFramesCachedOnly(on: display) where !frames.contains(frame) {
            frames.append(frame)
        }
        return (elements, frames)
    }

    /// Whether two AX frames describe the same on-screen control. AX reports
    /// frames in points and the chevron does not resize, so a sub-point
    /// tolerance separates "the same rect read twice" from a neighbour.
    static func frame(_ frame: CGRect, matches other: CGRect) -> Bool {
        abs(frame.minX - other.minX) < 0.5
            && abs(frame.minY - other.minY) < 0.5
            && abs(frame.width - other.width) < 0.5
            && abs(frame.height - other.height) < 0.5
    }

    private static func namespace(for app: NSRunningApplication) -> MenuBarItemTag.Namespace {
        namespace(forBundleIdentifier: app.bundleIdentifier, localizedName: app.localizedName)
    }

    /// Points within which two AX entries are one item vended twice. Both axes
    /// count, so stacked displays stay distinct.
    static let duplicateRevendPositionTolerance: CGFloat = 1

    /// Removes MenuBarAgent re-vends of items that are also published directly by
    /// their owning app.
    ///
    /// Keeps the direct-app copy, whose owner is right for persistence;
    /// agent-only entries are preserved.
    ///
    /// sorted must be ordered by bounds.minX.
    static func dropDuplicateMenuBarAgentRevends(_ sorted: [RawItem]) -> [RawItem] {
        let directOrigins = sorted
            .filter { $0.namespace != .menuBarAgent }
            .map { CGPoint(x: $0.bounds.minX, y: $0.bounds.minY) }
        guard !directOrigins.isEmpty else { return sorted }

        return sorted.filter { entry in
            guard entry.namespace == .menuBarAgent else { return true }
            let hasDirectTwin = directOrigins.contains {
                abs($0.x - entry.bounds.minX) <= duplicateRevendPositionTolerance &&
                    abs($0.y - entry.bounds.minY) <= duplicateRevendPositionTolerance
            }
            if hasDirectTwin {
                diagLog.debug(
                    "assemble: dropping MenuBarAgent re-vend title='\(entry.identityTitle)' at minX=\(entry.bounds.minX)"
                )
            }
            return !hasDirectTwin
        }
    }

    /// Produces a deterministic window identifier for an AX item.
    ///
    /// macOS 27 items have no real CGWindowID; failed CGS lookups fall back to
    /// stored bounds, so a stable synthetic ID is safe. The top bit avoids real
    /// IDs. Internal so PositionStoreItemSource can mint the same ID.
    static func syntheticWindowID(
        namespace: MenuBarItemTag.Namespace,
        title: String,
        instanceIndex: Int
    ) -> CGWindowID {
        let key = "\(namespace):\(title):\(instanceIndex)"
        // FNV-1a (32-bit), deterministic regardless of process seed.
        var hash: UInt32 = 0x811C_9DC5
        for byte in key.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 0x0100_0193
        }
        return CGWindowID(0x8000_0000 | (hash & 0x7FFF_FFFF))
    }
}

extension MenuBarItemAXProvider {
    /// The memo's answer and when its walk started, if it is no older than maxAge, else nil: a cold or stale memo is no answer (M2 S3).
    static func nativeOverflowMemo(on display: CGDirectDisplayID, maxAge: Duration) -> NativeOverflowSignals.Memo? {
        overflowObservationMemo.withLock { $0[display] }.flatMap {
            ContinuousClock.now - $0.readAt <= maxAge && $0.generation == currentChevronGeneration ? (reading: $0.observation, readAt: $0.readAt) : nil
        }
    }
}
