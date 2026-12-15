//
//  MenuBarItemAXProvider+ChevronFallback.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import os.lock

/// The chevron hit-test fallback for an extras-bar walk that found none, and its answer while the
/// strip cannot be hit-tested: a reveal mask is up, or Thaw is the menu bar owner.
nonisolated extension MenuBarItemAXProvider {
    /// Displays where the extras-bar walk has found the chevron, so a complete walk there that finds
    /// none means it is gone. A notchless display draws its chevron outside the bar and never joins.
    private static let displaysWhereWalkSeesChevron = OSAllocatedUnfairLock(
        initialState: Set<CGDirectDisplayID>()
    )

    private static let chevronLog = DiagLog(category: "MenuBarItemAXProvider")

    /// The displays whose strip is skipped while it can't be hit-tested, with no sighting or absence to answer from.
    private static let maskedSkips = OSAllocatedUnfairLock(initialState: ChevronMaskedSkips())

    /// Logs a change of whether display's strip is skipped (ChevronMaskedSkips).
    static func noteMaskedSkip(on display: CGDirectDisplayID, skipping: Bool) {
        switch maskedSkips.withLock({ $0.note(display, skipping: skipping) }) {
        case .started?:
            chevronLog.debug("chevron: skipping the strip on display \(display) while it cannot be hit-tested; no absence recorded")
        case .stopped?:
            chevronLog.debug("chevron: no longer skipping the strip on display \(display)")
        case nil:
            break
        }
    }

    /// The walk's chevron frames, or the strip hit-test's when the walk found none, and whether
    /// that hit-test gave up before finishing.
    static func chevronFrames(
        walkFrames: [CGRect],
        on display: CGDirectDisplayID,
        displayBounds: CGRect,
        generation: Int,
        attributeReadFailed: Bool,
        unframedControlCount: Int
    ) -> (frames: [CGRect], hitTestGaveUp: Bool) {
        let walkRulesOut = walkRulesOutChevron(
            on: display,
            frames: walkFrames,
            attributeReadFailed: attributeReadFailed,
            unframedControlCount: unframedControlCount
        )
        guard walkFrames.isEmpty else {
            return (walkFrames, false)
        }
        switch chevronObservationByHitTest(on: display, displayBounds: displayBounds, walkRulesOut: walkRulesOut, generation: generation) {
        case let .present(hitTestFrames):
            var seen = Set<CGRect>()
            return (hitTestFrames.filter { seen.insert($0).inserted }, false)
        case .absent:
            return ([], false)
        case .unavailable:
            return ([], true)
        }
    }

    /// Notes a sighting from the extras-bar walk, then whether this walk rules the chevron out.
    static func walkRulesOutChevron(
        on display: CGDirectDisplayID,
        frames: [CGRect],
        attributeReadFailed: Bool,
        unframedControlCount: Int
    ) -> Bool {
        let hasSeen = displaysWhereWalkSeesChevron.withLock { displays in
            if !frames.isEmpty {
                displays.insert(display)
            }
            return displays.contains(display)
        }
        return frames.isEmpty && walkRulesOutChevron(
            walkHasSeenChevron: hasSeen,
            attributeReadFailed: attributeReadFailed,
            unframedControlCount: unframedControlCount
        )
    }

    /// Whether a walk that found no chevron is proof there is none: only where the walk has seen
    /// one, and only from a read that completed and found no control it could not place.
    static func walkRulesOutChevron(
        walkHasSeenChevron: Bool,
        attributeReadFailed: Bool,
        unframedControlCount: Int
    ) -> Bool {
        walkHasSeenChevron && !attributeReadFailed && unframedControlCount == 0
    }

    /// A walk that rules the chevron out answers first. Otherwise a known chevron or an absence
    /// inside its cooldown stands, and anything else is unavailable.
    static func chevronObservationWhileMasked(
        hint: CGRect?,
        lastAbsentAt: ContinuousClock.Instant?,
        now: ContinuousClock.Instant,
        cooldown: Duration = chevronAbsenceCooldown(isBuiltIn: true),
        walkRulesOutChevron: Bool = false
    ) -> NativeOverflowReading {
        if walkRulesOutChevron {
            return .absent
        }
        if let hint {
            return .present([hint])
        }
        if let lastAbsentAt, now - lastAbsentAt < cooldown {
            return .absent
        }
        return .unavailable
    }
}

/// Which displays' chevron strips are skipped while they can't be hit-tested, so a skip is logged when it starts and when it
/// stops, not on every walk: with Rebrab's Settings in front on Menu Bar Layout, the live capture walks every 2.5 s.
nonisolated struct ChevronMaskedSkips: Equatable, Sendable {
    enum Change: Equatable, Sendable {
        case started
        case stopped
    }

    private(set) var displays: Set<CGDirectDisplayID> = []

    /// What changed for display, given whether its strip is skipped now; nil when nothing did.
    mutating func note(_ display: CGDirectDisplayID, skipping: Bool) -> Change? {
        if skipping {
            return displays.insert(display).inserted ? .started : nil
        }
        return displays.remove(display) != nil ? .stopped : nil
    }
}
