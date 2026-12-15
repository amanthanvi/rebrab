//
//  ChevronSweepGenerationTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SB-011: after an invalidation (a display change, an engine reset) no answer rests on a chevron sweep made before it,
/// whichever layer would have kept it: the sweep's own sighting and absence (`chevronObservationByHitTest`, cooldown and
/// masked) or the walk memo above it. The producer runs with injected hit-test results (the live probe is a stub today).
nonisolated private final class ScriptedChevronProbe: MenuBarChevronProbing, @unchecked Sendable {
    var replies: [NativeOverflowReading]
    var reads = 0
    /// Runs while a sweep is in flight, as an invalidation arriving mid-sweep does.
    var duringRead: (() -> Void)?

    init(_ replies: [NativeOverflowReading]) { self.replies = replies }

    func detectChevrons(in _: CGRect, additionalOwnerBundleIDs _: Set<String>) -> [CGRect] { [] }

    func readOverflowChevrons(in _: CGRect) -> NativeOverflowReading {
        reads += 1
        duringRead?()
        return replies.isEmpty ? .unavailable : replies.removeFirst()
    }
}

@MainActor
@Suite("Chevron sweep generations", .serialized)
struct ChevronSweepGenerationTests {
    private let display: CGDirectDisplayID = 0x5B01
    private let bounds = CGRect(x: 0, y: 0, width: 1600, height: 40)
    private let chevron = CGRect(x: 1200, y: 8, width: 24, height: 24)

    private func observe(_ probe: ScriptedChevronProbe, masked: Bool = false, generation: Int? = nil) -> NativeOverflowReading {
        MenuBarItemAXProvider.chevronObservationByHitTest(
            on: display, displayBounds: bounds, walkRulesOut: false,
            generation: generation ?? MenuBarItemAXProvider.currentChevronGeneration, masked: masked, probe: probe
        )
    }

    private func invalidate() { MenuBarItemAXProvider.invalidateChevronSweeps() }

    @Test("An absence inside its cooldown stops answering once an invalidation has passed")
    func aCooldownHitEndsWithTheInvalidation() {
        invalidate()
        #expect(observe(ScriptedChevronProbe([.absent])) == .absent)
        let inCooldown = ScriptedChevronProbe([.present([chevron])])
        #expect(observe(inCooldown) == .absent, "the cooldown answers without a sweep")
        #expect(inCooldown.reads == 0)

        invalidate()
        let after = ScriptedChevronProbe([.present([chevron])])
        #expect(observe(after) == .present([chevron]), "a new sweep answers, not the absence of before")
        #expect(after.reads == 1)
    }

    @Test("A masked read holds no sighting or absence from before the invalidation")
    func aMaskedHitEndsWithTheInvalidation() {
        invalidate()
        _ = observe(ScriptedChevronProbe([.present([chevron])]))
        #expect(observe(ScriptedChevronProbe([]), masked: true) == .present([chevron]), "a sighting stands while masked")
        invalidate()
        #expect(observe(ScriptedChevronProbe([]), masked: true) == .unavailable)

        _ = observe(ScriptedChevronProbe([.absent]))
        #expect(observe(ScriptedChevronProbe([]), masked: true) == .absent, "an absence stands while masked")
        invalidate()
        #expect(observe(ScriptedChevronProbe([]), masked: true) == .unavailable)
    }

    @Test("A sweep an invalidation overtook records nothing, even with the same display back")
    func aLateSweepRecordsNothing() {
        for late in [NativeOverflowReading.absent, .present([chevron])] {
            invalidate()
            let overtaken = ScriptedChevronProbe([late])
            overtaken.duringRead = { invalidate() }
            #expect(observe(overtaken) == late, "the walk that began it still hears its own sweep")

            #expect(observe(ScriptedChevronProbe([]), masked: true) == .unavailable, "nothing was recorded for a masked read")
            let next = ScriptedChevronProbe([.present([chevron])])
            #expect(observe(next) == .present([chevron]), "no cooldown or hint from the overtaken sweep")
            #expect(next.reads == 1)
        }
    }

    @Test("A fallback handed over by a walk an invalidation overtook before it began sweeps nothing and records nothing")
    func anOutdatedFallbackSweepsNothing() {
        invalidate()
        let walkGeneration = MenuBarItemAXProvider.currentChevronGeneration
        invalidate() // the display moved, or came back with the same ID: the walk holds its old geometry
        let old = ScriptedChevronProbe([.absent])
        #expect(observe(old, generation: walkGeneration) == .unavailable, "the old geometry is not swept")
        #expect(old.reads == 0)

        let next = ScriptedChevronProbe([.present([chevron])])
        #expect(observe(next) == .present([chevron]), "the next walk sweeps the strip, with no absence from the old one to answer")
        #expect(next.reads == 1)
        let sighting = ScriptedChevronProbe([.present([chevron])])
        #expect(observe(sighting, generation: MenuBarItemAXProvider.currentChevronGeneration) == .present([chevron]), "a walk of this generation sweeps")
        #expect(sighting.reads == 1, "a recorded sighting only aims the next sweep; the probe still answers")
    }

    @Test("The walk memo of an earlier generation answers nothing, and a late walk's record is refused")
    func theWalkMemoHasAGeneration() {
        invalidate()
        let now = ContinuousClock.now
        let generation = MenuBarItemAXProvider.currentChevronGeneration
        MenuBarItemAXProvider.recordObservation(.present([chevron]), on: display, readAt: now, generation: generation)
        #expect(MenuBarItemAXProvider.nativeOverflowMemo(on: display, maxAge: .seconds(5))?.reading == .present([chevron]))
        #expect(MenuBarItemAXProvider.reusableObservation(on: display, at: now, generation: generation) == .present([chevron]))

        invalidate()
        let current = MenuBarItemAXProvider.currentChevronGeneration
        #expect(MenuBarItemAXProvider.nativeOverflowMemo(on: display, maxAge: .seconds(5)) == nil)
        #expect(MenuBarItemAXProvider.reusableObservation(on: display, at: now, generation: current) == nil)

        // A walk that began before the invalidation and ends after it stores its own generation.
        MenuBarItemAXProvider.recordObservation(.absent, on: display, readAt: now, generation: generation)
        #expect(MenuBarItemAXProvider.nativeOverflowMemo(on: display, maxAge: .seconds(5)) == nil)
        #expect(MenuBarItemAXProvider.reusableObservation(on: display, at: now, generation: current) == nil)
    }
}
