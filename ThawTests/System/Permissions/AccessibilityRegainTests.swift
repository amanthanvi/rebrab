//
//  AccessibilityRegainTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// Accessibility back while Rebrab runs (ONB-016, T9): the helper's backoff is forgotten, the bar is read again, and
/// apps that still refuse after their time ask for a relaunch, which stays the person's to press.
@MainActor
@Suite("Accessibility regain", .serialized, .scratchDefaults)
struct AccessibilityRegainTests {
    @Test("Forgetting the helper's backoff lets the next walk ask at once, and says whether there was one")
    func helperBackoffResets() {
        var policy = UntrustedHelperPolicy()
        let now = ContinuousClock.now
        _ = policy.noteUntrusted(now: now)
        _ = policy.noteUntrusted(now: now)
        #expect(!policy.shouldAsk(now: now))
        let hadBackoff = policy.reset()
        #expect(hadBackoff)
        #expect(policy.shouldAsk(now: now))
        #expect(policy.untrustedCount == 0)
        let hadBackoffAgain = policy.reset()
        #expect(!hadBackoffAgain)
    }

    @Test("The regain resets the helper, reads the bar, waits, then asks for a relaunch only while apps refuse")
    func regainSteps() async {
        for refusers: Set<pid_t> in [[], [101, 102]] {
            let log = Log()
            await log.regain(refusers: refusers).run(stillTrusted: { true }, needsRelaunch: { log.steps.append("relaunch") })
            let expected = ["reset", "recache", "sleep \(AccessibilityRegain.refusalCheckDelay)", "refusers"] + (refusers.isEmpty ? [] : ["relaunch"])
            #expect(log.steps == expected)
        }
    }

    @Test("Accessibility gone again before the check: no read of the refusers and no relaunch")
    func lostAgainBeforeTheCheck() async {
        let log = Log()
        await log.regain(refusers: [101]).run(stillTrusted: { false }, needsRelaunch: { log.steps.append("relaunch") })
        #expect(log.steps == ["reset", "recache", "sleep \(AccessibilityRegain.refusalCheckDelay)"])
    }

    @Test("The watch starts with the engine or onboarding, never for Reduced Mode")
    func startsOutsideReducedMode() {
        let untrusted = AppPermissions(accessibility: AccessibilityPermission(stub: .init(check: { false }, request: { _ in })))
        let trusted = AppPermissions(accessibility: AccessibilityPermission(stub: .init(check: { true }, request: { _ in })))
        defer { [untrusted, trusted].forEach { $0.stopAllChecks() } }
        #expect(!AppState.runsReducedMode(permissions: untrusted), "onboarding")
        ReducedModeController.isChosen = true
        #expect(AppState.runsReducedMode(permissions: untrusted))
        #expect(!AppState.runsReducedMode(permissions: trusted), "the choice gives way to the grant")
        ReducedModeController.isKeptWithAccessibility = true
        #expect(AppState.runsReducedMode(permissions: trusted))
    }
}

@MainActor
private final class Log {
    var steps: [String] = []

    func regain(refusers: Set<pid_t>) -> AccessibilityRegain {
        AccessibilityRegain(
            resetHelperBackoff: { self.steps.append("reset") },
            recache: { self.steps.append("recache") },
            persistentRefusers: {
                self.steps.append("refusers")
                return refusers
            },
            sleep: { self.steps.append("sleep \($0)") }
        )
    }
}

/// The first complete read after Accessibility comes back, with the cache emptied while it was off, relocates nothing and
/// raises no New Items arrival (ONB-016, T9; #152). The pieces that decide it, each from a bar whose items are the ones
/// it had before: the arrivals follower, the arrival-order restore and the settled mirror.
@MainActor
@Suite("Accessibility regain: the first read", .serialized, .scratchDefaults)
struct AccessibilityRegainReadTests {
    private let suites = ScratchSuites(prefix: "AccessibilityRegainRead")
    private let fixture = ListingFixture(prefix: "AccessibilityRegainReadTests")
    private let ids = ["com.example.a:A", "com.example.b:B", "com.example.c:C"]

    @Test("Without Accessibility the walk reads nothing and its snapshot can't stand for the bar")
    func untrustedWalk() async {
        let reader = MenuBarItemAXProvider.WalkReader(isTrusted: { false }, read: { _, _, _, _, _ in ([], true, nil) })
        let (snapshot, _) = await MenuBarItemAXProvider.enumerateMenuBarItemsResilient(
            state: MenuBarScanState(), scope: .discovery, priorityPIDs: [], reader: reader
        )
        #expect(snapshot.items.isEmpty && !snapshot.completed && snapshot.knownInventory == .none)
    }

    @Test("Items back after an emptied cache aren't new, even where a new app's icon would be placed")
    func noArrival() throws {
        var arrivals = try #require(NewIconArrivals.baseline(current: ids, known: [], saved: []))
        for current in [[], ids, ids] {
            let placed = arrivals.placements(
                current: current, saved: ids, authored: { _ in .visible }, newItemsSection: .hidden, placesNewAppsInVisible: true
            )
            #expect(placed.isEmpty, "\(current.count) item(s) listed")
        }
    }

    @Test("The read after the regain restores no order, schedules no apply and leaves the record", arguments: [0, 1, 2])
    func noMove(baseline: Int) throws {
        // What the last complete read before the regain left: the bar as it was, nothing mirrored yet, or an empty read.
        let previousLive: Set<String>? = [Set(ids), nil, []][baseline]
        let controller = try fixture.controller(saved: ["visible": ids])
        let cache = fixture.cache(["a", "b", "c"])
        fixture.observe(controller, cache, drawn: ids)
        let manager = MenuBarItemManager(defaultsStore: suites.store())
        manager.savedSectionOrder = ["visible": ids]
        let published = RebrabMenuBarBackend().rebucket(cache, hider: controller, allowsAlwaysHidden: false)
        manager.lastMirroredLiveVisibleIdentifiers = previousLive
        let restore = manager.visibleOrderPreservedAcrossArrival(mirrored: manager.computeSectionOrder(from: published), cache: published)
        manager.lastMirroredLiveVisibleIdentifiers = previousLive
        manager.mirrorSavedSectionOrderIfSettled(from: published, displays: [CGRect(x: 0, y: 0, width: 1920, height: 1080)], controller: controller)
        #expect(restore == nil)
        #expect(controller.sectionItemOrder[.visible] == ids)
        #expect(!manager.authoredVisibleOrderPendingPhysicalApply)
    }
}
