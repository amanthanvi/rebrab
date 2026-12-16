//
//  RebrabSectionController+Reveal.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel

/// Reveal and rehide, Present (a temporary reveal of one item) and the Clock
/// bridge: what the controller shows, apart from what it records.
extension RebrabSectionController {
    // MARK: Reveal and rehide

    func show(_ section: MenuBarSectionName, reconcileBoundary _: Bool, synchronizeOrder: Bool) {
        guard !isEndingSession else { return }
        // The Rebrab icon belongs to Visible; showing Visible reveals what Hidden holds.
        let target: MenuBarSectionName = section == .visible ? .hidden : section
        // A reveal already in force: the pending cause and display aren't this one's (#132 round 2, item 13).
        guard revealedSection != target else {
            pendingReveal = nil
            return
        }
        context?.revealWillStart(alreadyRevealed: revealedSection != nil)
        invalidateReplayPlan()
        revealedSubject.send(target)
        noteRevealOrigin()
        ExplicitLayoutEdit.automaticTask { [self] in
            await applyNow()
            guard synchronizeOrder, revealedSection == target else { return }
            await context?.restoreOrder(revealing: target)
        }
    }

    func hideRevealedSections() {
        guard revealedSection != nil else { return }
        invalidateReplayPlan()
        revealedSubject.send(nil)
        revealOrigin = nil
        roomState.row = nil
        scheduleApply()
    }

    func revealItemTemporarily(_ identifier: String) {
        _ = beginTemporaryItemReveal(identifier)
    }

    func beginTemporaryItemReveal(_ identifier: String) -> UInt64 {
        beginTemporaryItemReveal(identifier, grantID: nil)
    }

    func beginTemporaryItemReveal(_ identifier: String, grantID: UInt64?) -> UInt64 {
        let key = SectionLayoutRecord.key(identifier)
        nextPresentationToken &+= 1
        let token = nextPresentationToken
        guard !isEndingSession else { return token }
        activeTemporaryReveals[key, default: []].append(ActiveTemporaryReveal(token: token, grantID: grantID))
        let inserted = presenting.insert(key).inserted
        // Re-plan whenever key enters presenting OR a newly granted reveal joins an existing
        // (potentially lock-filtered grantless) entry so the newly authorized item shows.
        if inserted || grantID != nil {
            scheduleApply()
        }
        return token
    }

    func scheduleTemporaryItemConceal(_ identifier: String) {
        let key = SectionLayoutRecord.key(identifier)
        guard presenting.contains(key), let token = activeTemporaryReveals[key]?.last?.token else { return }
        scheduleTemporaryItemConceal(identifier, token: token)
    }

    func scheduleTemporaryItemConceal(_ identifier: String, token: UInt64) {
        let key = SectionLayoutRecord.key(identifier)
        guard presenting.contains(key),
              let index = activeTemporaryReveals[key]?.firstIndex(where: { $0.token == token })
        else { return }
        activeTemporaryReveals[key]?[index].concealTask?.cancel()
        let interval = context?.tempShowInterval ?? 15
        let task = ExplicitLayoutEdit.automaticTask { [weak self] in
            // Present (ADR 0014): hide again once the item's menu has closed. An item whose menu never
            // opened goes back after the temporary-show interval; one whose menu is open never does.
            let start = ContinuousClock.now
            var sawMenu = false
            while !Task.isCancelled {
                let isOpen = await self?.context?.isMenuOpen(forItem: key) == true
                if isOpen {
                    sawMenu = true
                } else if sawMenu || start.duration(to: .now) >= .seconds(max(1, interval)) {
                    break
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard !Task.isCancelled, let self else { return }
            endTemporaryItemReveal(key, token: token)
        }
        activeTemporaryReveals[key]?[index].concealTask = task
    }

    func concealTemporarilyRevealedItem(_ identifier: String) {
        let key = SectionLayoutRecord.key(identifier)
        let entries = activeTemporaryReveals.removeValue(forKey: key) ?? []
        for entry in entries {
            entry.concealTask?.cancel()
        }
        guard presenting.remove(key) != nil else { return }
        // End only the explicit item grants owned by the ended presentations (MB-SEC-056);
        // a grantless presentation notifies observers with nil grantID so unrelated grants survive.
        let grantIDs = entries.compactMap(\.grantID)
        if grantIDs.isEmpty {
            context?.presentationEnded(key, grantID: nil)
        } else {
            for grantID in grantIDs {
                context?.presentationEnded(key, grantID: grantID)
            }
        }
        scheduleApply()
    }

    func endTemporaryItemReveal(_ identifier: String, token: UInt64) {
        let key = SectionLayoutRecord.key(identifier)
        guard var entries = activeTemporaryReveals[key],
              let index = entries.firstIndex(where: { $0.token == token })
        else { return }
        let removed = entries.remove(at: index)
        removed.concealTask?.cancel()
        if entries.isEmpty {
            activeTemporaryReveals[key] = nil
            let wasPresenting = presenting.remove(key) != nil
            if let grantID = removed.grantID {
                context?.presentationEnded(key, grantID: grantID)
            } else if wasPresenting {
                context?.presentationEnded(key, grantID: nil)
            }
            if wasPresenting {
                scheduleApply()
            }
        } else {
            activeTemporaryReveals[key] = entries
            if !removed.overflowRoom.isEmpty { scheduleRoomReplan() }
            if let grantID = removed.grantID {
                context?.presentationEnded(key, grantID: grantID)
            }
        }
    }

    func concealItemTemporarily(_: String) { /* No caller; per-app hiding cannot hide one visible item alone. */ }

    func revealTransientlyConcealedItem(_: String) { /* See concealItemTemporarily(_:). */ }

    func setSectionOrder(from items: [MenuBarItem], for section: MenuBarSectionName) {
        retain(items)
        setSectionOrder(items.map(\.uniqueIdentifier), for: section)
    }

    func refresh(forceRestrictionPulse _: Bool, forceReapply _: Bool) {
        scheduleApply()
    }

    // MARK: Clock bridge

    /// While Standard hiding holds an assertion, macOS keeps Notification
    /// Center from opening on a Clock click; the bridge lifts the assertion.
    var shouldBridgeClockActivation: Bool {
        !isEndingSession && !zenRequested && !hider.isPerApp && isHidingAvailable && hider.requiresClockBridge(for: appliedPlan)
    }

    /// A scheduled apply alone does not mean macOS has released the bar. A mode change,
    /// Zen, stand-down or the lock deadline also invalidates delayed events.
    var isReadyForClockReplay: Bool {
        !isEndingSession && !hider.isPerApp && isHidingAvailable && isClockBridgeShowingBar()
            && appliedPlan.isClockRelease && !hider.requiresClockBridge(for: appliedPlan)
    }

    func beginClockActivationBridge(scope: ClockActivationBridgeScope) -> Bool {
        // The Clock is always allowed, so a Clock-only lift changes nothing.
        guard !isEndingSession, scope == .global, shouldBridgeClockActivation, !bridgingClock else { return false }
        bridgingClock = true
        // Every lease records when it was taken, and the plan is made again at the cap: with a lock configured then, or
        // turned on meanwhile, the bar shows for a fixed time from here, and a click or key can't extend it.
        let acquired = clockBridgeTime.now()
        clockBridgeAcquired = acquired
        let sleep = clockBridgeTime.sleep
        ExplicitLayoutEdit.automaticTask { [weak self] in
            await sleep(acquired + Self.lockedClockBridgeLimit)
            guard let self, self.clockBridgeAcquired == acquired else { return }
            self.scheduleApply()
        }
        scheduleApply()
        return true
    }

    func endClockActivationBridge() {
        guard bridgingClock else { return }
        bridgingClock = false
        clockBridgeAcquired = nil
        scheduleApply()
    }

    /// Bound on the requested lift with a lock. macOS may take longer to redraw the bar.
    static let lockedClockBridgeLimit: Duration = .milliseconds(1200)

    /// Whether the Clock bridge shows the whole bar at now (the bridge's clock by default): for the lease, or, with a lock
    /// configured, until its fixed end.
    func isClockBridgeShowingBar(at now: ContinuousClock.Instant? = nil) -> Bool {
        let now = now ?? clockBridgeTime.now()
        guard bridgingClock, !zenRequested else { return false }
        guard context?.isAnyRevealLockOn == true, let acquired = clockBridgeAcquired else { return true }
        return now < acquired + Self.lockedClockBridgeLimit
    }
}

/// One owner of a temporary item reveal, binding its reveal token, optional item grant ID,
/// and auto-conceal task so overlapping opens keep independent lifetimes and leave zero
/// grants behind once every owner ends.
struct ActiveTemporaryReveal {
    let token: UInt64
    let grantID: UInt64?
    var concealTask: Task<Void, Never>?
    var overflowRoom: [MenuBarItem] = []
}

/// The Clock bridge's time (#276): when a lease is taken and the plan read, and the wait until its fixed end. The continuous
/// clock, unless a test drives it, so the fixed end is checked on every run however busy the main actor is.
struct ClockBridgeTime {
    var now: @MainActor () -> ContinuousClock.Instant = { ContinuousClock.now }
    var sleep: @MainActor (ContinuousClock.Instant) async -> Void = { try? await Task.sleep(until: $0, clock: .continuous) }
}
