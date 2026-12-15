//
//  MenuBarItemManager+Persistence.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import MenuBarModel
import ThawLayout

extension MenuBarItemManager {
    /// Returns a persistable string key for the given section name (its raw
    /// value).
    func sectionKey(for section: MenuBarSection.Name) -> String {
        section.rawValue
    }

    /// Returns the section name for the given persisted key, if valid. The
    /// persisted key is the enum's raw value.
    func sectionName(for key: String) -> MenuBarSection.Name? {
        MenuBarSection.Name(rawValue: key)
    }

    /// Lives in the ThawLayout package; the alias keeps MenuBarItemManager.NewItemsPlacement working.
    typealias NewItemsPlacement = ThawLayout.NewItemsPlacement

    func loadKnownItemIdentifiers() {
        let key = "MenuBarItemManager.knownItemIdentifiers"
        let defaults = defaultsStore
        if let stored = defaults.array(forKey: key) as? [String] {
            knownItemIdentifiers = Set(stored.map(MenuBarItemTag.canonicalPersistentIdentifier))
        }
    }

    func persistKnownItemIdentifiers() {
        let key = "MenuBarItemManager.knownItemIdentifiers"
        let defaults = defaultsStore
        defaults.set(
            Array(Set(knownItemIdentifiers.map(MenuBarItemTag.canonicalPersistentIdentifier))),
            forKey: key
        )
    }

    /// Compares one settled inventory with the apps that hosted items last
    /// session, and publishes the ones still missing.
    func noteUnseenMenuBarHosts(in cache: ItemCache, running: RunningApplicationSnapshot) {
        guard !barSettling.isSettling, !areControlItemsMissing else { return }
        let key = UnseenMenuBarHosts.defaultsKey
        let defaults = defaultsStore
        var tracker = unseenHosts
            ?? UnseenMenuBarHosts(expected: defaults.dictionary(forKey: key) as? [String: Int] ?? [:])

        let ourBundleID = Bundle.main.bundleIdentifier ?? ""
        func isTracked(_ bundle: String) -> Bool {
            !SharedConstants.isAppleBundleIdentifier(bundle) && !bundle.hasPrefix(ourBundleID)
        }
        let bundlesByPID = running.bundleIdentifiersByPID
        let seen = Set(cache.managedItems.compactMap { item in
            bundlesByPID[item.sourcePID ?? item.ownerPID]
        }.filter(isTracked))
        // Natively hidden apps publish nothing on purpose.
        let nativelyHidden = appState?.menuBarManager.nativeHiddenBundleIDs ?? []
        let running = Set(bundlesByPID.values.filter(isTracked)).subtracting(nativelyHidden)

        // An app switched off in System Settings, or one that answers with no items, is not being missed.
        let candidates = tracker.candidates(seen: seen, running: running)
        let answeredEmpty = MenuBarItemAXProvider.processesAnsweringWithNoItems()
        let quiet = MenuBarAllowState.switchedOff(among: candidates)
            .union(answeredEmpty.compactMap { bundlesByPID[$0] })

        if tracker.update(seen: seen, running: running, quiet: quiet, now: .now) {
            let flagged = tracker.flagged
            if !flagged.isEmpty {
                MenuBarItemManager.diagLog.warning(
                    "menu bar items expected from running apps are not visible to the walk: \(flagged.sorted())"
                )
            }
            unseenHostBundleIDs = flagged
        }
        unseenHosts = tracker

        let persisted = tracker.persisted()
        if persisted != lastPersistedExpectedHosts {
            defaults.set(persisted, forKey: key)
            lastPersistedExpectedHosts = persisted
        }
    }

    /// Drops the pending-relocation ledger persisted by older builds.
    ///
    /// The ledger belonged to the temporary-show reveal path, which is gone:
    /// the entries only made the setup pass try to move items to destinations
    /// that no longer mean anything. Reading and clearing the keys once removes
    /// them from the user's defaults.
    func purgeLegacyPendingRelocations() {
        let defaults = defaultsStore
        let relocationKey = "MenuBarItemManager.pendingRelocations"
        let destinationKey = "MenuBarItemManager.pendingReturnDestinations"
        let relocationCount = (defaults.dictionary(forKey: relocationKey) as? [String: String])?.count ?? 0
        let destinationCount = (defaults.dictionary(forKey: destinationKey) as? [String: [String: String]])?.count ?? 0
        defaults.removeObject(forKey: relocationKey)
        defaults.removeObject(forKey: destinationKey)
        if relocationCount > 0 || destinationCount > 0 {
            MenuBarItemManager.diagLog.info(
                """
                Dropped \(relocationCount) pending relocation(s) and \
                \(destinationCount) return destination(s) left by an older build
                """
            )
        }
    }

    func loadPinnedBundleIDs() {
        let defaults = defaultsStore
        if let hidden = defaults.array(forKey: "MenuBarItemManager.pinnedHiddenBundleIDs") as? [String] {
            pinnedHiddenBundleIDs = Set(hidden)
        }
        if let alwaysHidden = defaults.array(forKey: "MenuBarItemManager.pinnedAlwaysHiddenBundleIDs") as? [String] {
            pinnedAlwaysHiddenBundleIDs = Set(alwaysHidden)
        }
    }

    func persistPinnedBundleIDs() {
        let defaults = defaultsStore
        defaults.set(Array(pinnedHiddenBundleIDs), forKey: "MenuBarItemManager.pinnedHiddenBundleIDs")
        defaults.set(Array(pinnedAlwaysHiddenBundleIDs), forKey: "MenuBarItemManager.pinnedAlwaysHiddenBundleIDs")
    }

    func loadSavedSectionOrder() {
        if let stored = defaultsStore.dictionary(forKey: SavedSectionOrderDefaults.key) as? [String: [String]] {
            savedSectionOrder = Self.canonicalizedSectionOrder(stored)
        }
    }

    func loadNewItemsPlacementPreference() {
        if let data = defaultsStore.data(forKey: Defaults.Key.newItemsPlacementData.rawValue),
           let stored = try? JSONDecoder().decode(NewItemsPlacement.self, from: data)
        {
            newItemsPlacement = NewItemsPlacement(
                sectionKey: stored.sectionKey,
                anchorIdentifier: stored.anchorIdentifier.map(MenuBarItemTag.canonicalPersistentIdentifier),
                relation: stored.relation
            )
            return
        }

        let storedSection = defaultsStore.string(forKey: Defaults.Key.newItemsSection.rawValue) ?? ""
        let resolvedSection = sectionName(for: storedSection) ?? .hidden
        newItemsPlacement = NewItemsPlacement(
            sectionKey: sectionKey(for: resolvedSection),
            anchorIdentifier: nil,
            relation: .sectionDefault
        )
    }

    func persistNewItemsPlacementPreference() {
        defaultsStore.set(newItemsPlacement.sectionKey, forKey: Defaults.Key.newItemsSection.rawValue)
        let placement = NewItemsPlacement(
            sectionKey: newItemsPlacement.sectionKey,
            anchorIdentifier: newItemsPlacement.anchorIdentifier.map(MenuBarItemTag.canonicalPersistentIdentifier),
            relation: newItemsPlacement.relation
        )
        do {
            let data = try JSONEncoder().encode(placement)
            defaultsStore.set(data, forKey: Defaults.Key.newItemsPlacementData.rawValue)
        } catch {
            // Keep the last placement that encoded rather than clearing a
            // working preference.
            MenuBarItemManager.diagLog.error("Could not encode the New Items placement; keeping the stored one: \(error)")
        }
    }

    func persistSavedSectionOrder() {
        savedSectionOrder = Self.canonicalizedSectionOrder(savedSectionOrder)
        // While the saved layout is held, the saved order stays as stored: it's the person's one readable copy until Set
        // Aside has copied it, and the record in use is made from it (#474).
        guard (rulesController as? RebrabSectionController)?.isLayoutHeld != true else { return }
        defaultsStore.set(savedSectionOrder, forKey: SavedSectionOrderDefaults.key)
    }

    /// Hands a mirror to the controller and adopts its committed order, since it may refuse membership changes.
    func adoptMirroredOrder(
        _ resolved: [String: [String]],
        controller: (any MenuBarSectionControlling)?
    ) {
        if let controller, let adopter = controller as? any MenuBarObservedOrderAdopting {
            adopter.adoptObservedOrder(OrderRecording.observedOrder(from: resolved))
            adoptControllerOrder(from: controller)
            return
        }
        guard resolved != savedSectionOrder else { return }
        savedSectionOrder = resolved
        persistSavedSectionOrder()
        MenuBarItemManager.diagLog.debug(
            "Mirrored macOS 27 section order: \(resolved.mapValues(\.count))"
        )
    }

    /// Takes the order the controller committed as Thaw's own saved order, so the two agree after it normalized.
    /// Does not invalidate a swap-paused explicit Layout apply: routine cache mirrors call this through
    /// ``adoptMirroredOrder`` even when the controller record did not change (Sol B2).
    func adoptControllerOrder(from controller: any MenuBarSectionControlling) {
        savedSectionOrder = OrderRecording.savedOrder(from: controller.sectionItemOrder)
        persistSavedSectionOrder()
    }

    /// A superseding layout actually committed (swap, profile apply, backup restore, Rebuild, reset): advances the
    /// committed layout revision, suppresses any paused explicit Layout apply, and clears its physical-apply guard
    /// only when a paused edit was actually suppressed (leaving a forward swap landing's own guard intact). It leaves a
    /// concealed write an earlier Layout edit queued: that write re-derives from the record at Stages 1 and 3, so after a
    /// real replacement it writes this layout's order (or drops and queues a write of it), and after a commit that
    /// replaced nothing it writes the edit (SF-1, lead ruling of 12-08).
    func noteSupersedingLayoutCommitted() {
        let hadSuspended = authoredVisibleOrderApply.suspended != nil
        authoredVisibleOrderApply.noteLayoutCommitted()
        if hadSuspended, !authoredVisibleOrderApply.isPending {
            authoredVisibleOrderPendingPhysicalApply = false
        }
    }

    /// Pauses any pending explicit Layout apply for a swap's `prepare()` while preserving its authored order,
    /// moved IDs, and physical-apply guard until a replacement commits or the lane clears unchanged (Sol B3, Opus N1).
    func suspendExplicitOrderApplyForSwap() -> Set<String> {
        let pending = authoredVisibleOrderApply
        let hadExplicit = pending.isPending && pending.isExplicit
        let moved = hadExplicit ? pending.moved : []
        let savedVisible = hadExplicit ? (savedSectionOrder[sectionKey(for: .visible)] ?? []) : []
        cancelPendingSectionOrderApply()
        if hadExplicit {
            pending.suspendForSwap(moved: moved, savedVisibleOrder: savedVisible)
            authoredVisibleOrderPendingPhysicalApply = true
            repairs.onLaneIdle = { [weak self] in self?.resumeSuspendedExplicitOrderApplyIfUnchanged() }
        }
        forgetMissingRepublishMemory()
        return moved
    }

    /// Resumes a paused explicit Layout apply if no superseding layout has committed since `prepare()` paused it,
    /// reconciling the authored order and moved IDs with the controller's current Visible membership. An empty
    /// Visible list from an installed operational controller is authoritative and clears stale saved order/guards.
    func resumeSuspendedExplicitOrderApplyIfUnchanged() {
        guard let suspended = authoredVisibleOrderApply.takeSuspendedIfUnchanged() else { return }
        let visibleKey = sectionKey(for: .visible)
        let resumedMoved: Set<String>
        if let controller = rulesController, controller.isOperational {
            let currentVisible = MenuBarItemTag.canonicalPersistentIdentifiers(
                controller.sectionItemOrder[.visible] ?? []
            )
            guard !currentVisible.isEmpty else {
                savedSectionOrder.removeValue(forKey: visibleKey)
                persistSavedSectionOrder()
                authoredVisibleOrderPendingPhysicalApply = false
                return
            }
            let currentSet = Set(currentVisible)
            let kept = suspended.savedVisibleOrder.filter { currentSet.contains($0) }
            let keptSet = Set(kept)
            let added = currentVisible.filter { !keptSet.contains($0) }
            savedSectionOrder[visibleKey] = kept + added
            resumedMoved = suspended.moved.intersection(currentSet)
        } else {
            if !suspended.savedVisibleOrder.isEmpty {
                savedSectionOrder[visibleKey] = suspended.savedVisibleOrder
            }
            resumedMoved = suspended.moved
        }
        ExplicitLayoutEdit.$isActive.withValue(true) {
            EditScope.$moved.withValue(resumedMoved) {
                scheduleSectionOrderApply(for: .visible)
            }
        }
    }

    /// Applies a profile's layout to the controller, then keeps the order it committed rather than the profile's. A
    /// profile, a backup restore or Rebuild names every item's section, so the swap ends here, once it commits, and not
    /// when one that refuses starts (MenuBarManager.stopSwap), and each folder's notes become the new sections (#291).
    @discardableResult
    func commitProfileLayout(
        itemSectionMap: [String: String],
        itemOrder: [String: [String]],
        to controller: any MenuBarSectionControlling,
        groupsChanged: Bool = false,
        input: SpacerAssignmentResolver.Input = .local
    ) -> SpacerAssignmentResolver.Result? {
        cancelPendingSectionOrderApply()
        noteSupersedingLayoutCommitted()
        let receipt = (controller as? RebrabSectionController)?.commitProfileLayout(itemSectionMap: itemSectionMap, itemOrder: itemOrder, input: input)
        if receipt == nil { controller.applyProfileLayout(itemSectionMap: itemSectionMap, itemOrder: itemOrder) }
        adoptControllerOrder(from: controller)
        // An inert controller committed nothing, and an unsaved record replaced nothing: the swap stays (wringer 01#3).
        if SwapController.replacementCommitted(on: controller) { appState?.menuBarManager.clearSwapState() }
        if groupsChanged || receipt?.onlyCorrectedSpacers != true { appState?.groupFolders.resavePriorSections() }
        return receipt
    }

    /// Resets the controller's assignment, then keeps the order it left rather than clearing Thaw's copy.
    /// The controller decides what survives a reset, such as the Visible order. A reset reassigns every item, so the
    /// swap ends here, once it commits, and each folder's notes become the new sections (#291).
    func resetControllerAssignment(
        to assignment: [String: MenuBarSectionName],
        controller: any MenuBarSectionControlling
    ) {
        cancelPendingSectionOrderApply()
        noteSupersedingLayoutCommitted()
        controller.resetAssignment(to: assignment)
        adoptControllerOrder(from: controller)
        if SwapController.replacementCommitted(on: controller) { appState?.menuBarManager.clearSwapState() }
        appState?.groupFolders.resavePriorSections()
    }

    /// resetControllerAssignment in the lane profile applies, restores, Rebuild and swaps commit in, so a swap can't
    /// commit between a reset's start and its own commit (round 5 on #62).
    func resetControllerAssignmentInLane(to assignment: [String: MenuBarSectionName], controller: any MenuBarSectionControlling) async {
        repairs.request(.profileLayoutApply, cause: .profileApplied)
        let hold = await repairs.enter(.profileLayoutApply, priority: .user)
        defer { if let hold { repairs.leave(hold) } }
        resetControllerAssignment(to: assignment, controller: controller)
    }

    private static func canonicalizedSectionOrder(
        _ order: [String: [String]]
    ) -> [String: [String]] {
        order.mapValues(MenuBarItemTag.canonicalPersistentIdentifiers)
    }

    /// Drops only _NS:<number> titles, which AppKit regenerates on every
    /// relaunch, so they never match again.
    ///
    /// Unresolvable owners are kept: helpers may be inner bundles
    /// LaunchServices never indexes, and absence from one walk proves nothing.
    /// Quit apps and non-bundle owners are kept too.
    func pruneSavedSectionOrderGhosts() {
        var removed: [String] = []
        savedSectionOrder = savedSectionOrder.mapValues { identifiers in
            identifiers.filter { identifier in
                guard let title = MenuBarItemTag.persistentIdentifierParts(identifier)?.title else {
                    return true
                }
                if title.contains(/^_NS:\d+$/) {
                    removed.append(identifier)
                    return false
                }
                return true
            }
        }
        guard !removed.isEmpty else { return }
        MenuBarItemManager.diagLog.info(
            "pruneSavedSectionOrderGhosts: removed \(removed.count) unreachable entries: \(removed.joined(separator: ", "))"
        )
        persistSavedSectionOrder()
    }
}
