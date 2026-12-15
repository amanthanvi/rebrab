//
//  CaptureHiddenItemsRevealLockTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056, wringer 02#1: Capture Hidden Items reveals, photographs, publishes and tallies no item behind a reveal lock.
/// A lock that comes on while a batch settles takes its locked items out before the screenshot, one that comes on during
/// the screenshot takes them out before anything is published, and the session still conceals what it revealed. The bar is
/// the scripted fixture's; nothing is drawn.
@MainActor
@Suite("Reveal lock: Capture Hidden Items", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct CaptureHiddenItemsRevealLockTests {
    /// An item in Hidden too, off the scripted bar, for a batch that comes after a relock.
    private static let later = CaptureWorld.makeItem("Later", x: 1200, windowID: 103)

    /// The capture world, its gate locking Hidden, where Fresh and Later are assigned, with Retried assigned to Visible.
    /// Hidden is granted, so all are open until a test relocks.
    private func world(gated: Bool) throws -> (CaptureWorld, RevealingSectionController, RevealGate) {
        let world = try CaptureWorld(gated: gated)
        world.cache.clearCaptureFailures(tags: [world.retried.tag])
        let defaults = try RevealLockFixture.defaults()
        let gate = RevealLockFixture.gate(RevealLockScript(), RevealLockClock(), defaults, locking: [.hidden])
        let assignment = [world.fresh.uniqueIdentifier: MenuBarSectionName.hidden, Self.later.uniqueIdentifier: .hidden, world.retried.uniqueIdentifier: .visible]
        RevealLockFixture.assign(assignment, in: defaults)
        gate.noteSettingsChanged()
        gate.installSectionGrants(gate.grant(), for: [.hidden])
        world.appState.menuBarManager.revealGate = gate
        return (world, RevealingSectionController(itemManager: world.appState.itemManager), gate)
    }

    /// One batch through the production loop, pressed in host when given, whileSettling run as the reveal settles, each
    /// requested item answered by its live one. Returns the items it reached.
    @discardableResult
    private func capture(
        _ batch: [MenuBarItem],
        then later: [[MenuBarItem]] = [],
        in world: CaptureWorld,
        controller: RevealingSectionController,
        host: RevealGate.CaptureHost? = nil,
        whileSettling: @escaping @MainActor () -> Void = {},
        live: @escaping @MainActor (MenuBarItem) -> MenuBarItem = { $0 }
    ) async -> [MenuBarItem] {
        await world.cache.captureRevealBatches(
            [batch] + later,
            controller: controller,
            target: .init(displayID: CaptureWorld.display, admittedDisplayID: world.appState.itemManager.itemDisplayID, scale: 2, host: host),
            appState: world.appState,
            sources: .init(
                settledItems: { batch in
                    whileSettling()
                    return batch.map { (requested: $0, live: live($0)) }
                },
                renderSettle: { _ in .settled },
                reader: world.reader
            )
        )
    }

    @Test("A lock that comes on while a batch settles takes its locked item out before the screenshot; all of it is concealed")
    func relockWhileSettlingPrunesBeforeTheScreenshot() async throws {
        let (world, controller, gate) = try world(gated: false)
        await capture([world.fresh, world.retried], in: world, controller: controller) { gate.relockAndHide(because: "a test relocks") }

        #expect(await world.reader.validatedTags == [world.retried.tag], "no pixels of the locked item are asked for")
        #expect(world.cache.capturesByTag[world.fresh.tag] == nil)
        #expect(world.cache.capturesByTag[world.retried.tag] != nil, "the open one is published")
        #expect(controller.concealed == [world.fresh, world.retried].map(\.uniqueIdentifier))
    }

    @Test("A batch a lock leaves nothing of takes no screenshot and is concealed, the next goes on, and one locked at its turn isn't revealed")
    func allLockedTakesNoScreenshot() async throws {
        let (world, controller, gate) = try world(gated: false)
        let strikes = world.state.ledger[world.fresh.tag]?.failureCount
        var settles = 0
        // The relock as Fresh's batch settles covers Later, the last batch, by its turn.
        let reached = await capture([world.fresh], then: [[world.retried], [Self.later]], in: world, controller: controller) {
            settles += 1
            gate.relockAndHide(because: "a test relocks")
        }

        #expect(await world.reader.validatedTags == [world.retried.tag], "no pixels of the locked batch are asked for")
        #expect(world.cache.capturesByTag[world.fresh.tag] == nil && world.state.ledger[world.fresh.tag]?.failureCount == strikes)
        #expect(world.cache.capturesByTag[world.retried.tag] != nil, "the next batch is captured")
        #expect(controller.concealed == [world.fresh, world.retried].map(\.uniqueIdentifier))
        #expect(!controller.revealed.contains(Self.later.uniqueIdentifier), "the batch locked at its turn isn't revealed")
        #expect(settles == 4, "nor waited on: two reads for each of the first two batches")
        #expect(!reached.contains { $0.tag == Self.later.tag }, "nor its retake used up")
    }

    @Test("A pair is open only while its requested and its live item both are")
    func pairsScreenByBothItems() throws {
        let (world, _, gate) = try world(gated: false)
        gate.relockAndHide(because: "a test relocks")
        let pairs: RevealCaptureSession.RevealedPairs = [(world.fresh, world.retried), (world.retried, world.fresh), (world.retried, world.retried)]
        #expect(MenuBarItemImageCache.unscreened(pairs, by: gate).map(\.live.tag) == [world.retried.tag])
    }

    @Test("A lock that comes on during the screenshot keeps the locked item's picture, strike and forgiveness out of the cache")
    func relockDuringTheScreenshotPrunesBeforePublishing() async throws {
        let (world, controller, gate) = try world(gated: true)
        let strikes = world.state.ledger[world.fresh.tag]?.failureCount

        let pass = Task { await capture([world.fresh, world.retried], in: world, controller: controller) }
        await world.gate.waitUntilArrived()
        gate.relockAndHide(because: "a test relocks")
        await world.gate.release()
        _ = await pass.value

        #expect(world.cache.capturesByTag[world.fresh.tag] == nil, "taken, then not published")
        #expect(world.state.ledger[world.fresh.tag]?.failureCount == strikes, "nor forgiven")
        #expect(world.cache.capturesByTag[world.retried.tag] != nil)
        #expect(controller.concealed == [world.fresh, world.retried].map(\.uniqueIdentifier))
    }

    /// Fresh opened on the item grant a press mints under Hidden's grant, after the press's own hide relocked Hidden:
    /// cropped off the scripted bar as the opened-item capture crops it, admitted first, then committed after between.
    private func commitOpened(_ world: CaptureWorld, _ gate: RevealGate, between: @MainActor () -> Void = {}) async throws -> Bool {
        try #require(gate.beginPresentationClick(world.fresh.uniqueIdentifier, isConcealed: false).mintedItemGrantID != nil)
        gate.relock()
        try #require(gate.isScreened(world.fresh.uniqueIdentifier), "the press's hide relocked Hidden")
        let admission = CapturePublicationPolicy.admit(layout: world.appState.itemManager.layoutPublication, displayID: CaptureWorld.display)
        let pass = await world.cache.boundsCropper.crop(
            AXBoundsCropper.Request(items: [(world.fresh, world.fresh.bounds)], displayID: CaptureWorld.display, validateFreshBounds: true, seatsOnDrawnBar: true),
            using: world.reader, skipping: { _ in false }
        )
        try #require(pass.captured[world.fresh.tag] != nil)
        between()
        return world.cache.commitOpenedItemPicture(pass, shown: (world.fresh, world.fresh), admission: admission, appState: world.appState)
    }

    @Test("An item opened on its own grant keeps its picture after the press's own hide relocks its section")
    func openedItemOnItsGrantIsPublished() async throws {
        let (world, _, gate) = try world(gated: false)
        #expect(try await commitOpened(world, gate))
        #expect(world.cache.capturesByTag[world.fresh.tag] != nil)
    }

    @Test("An opened item whose grant ends between the crop and the commit gets no picture")
    func openedItemWhoseGrantEndedIsNotPublished() async throws {
        let (world, _, gate) = try world(gated: false)
        #expect(try await commitOpened(world, gate) { gate.relockAndHide(because: "a test relocks") } == false)
        #expect(world.cache.capturesByTag[world.fresh.tag] == nil)
    }

    @Test("The prewarm lists only open items, and says whether a hidden section is locked")
    func prewarmIsScreened() throws {
        let lists = try RevealLockListsWorld()
        let pal = RevealLockListsWorld.item(app: "Pal", "Pal")
        let sol = RevealLockListsWorld.item(app: "Sol", "Sol")
        lists.world.seat([pal, sol], in: .hidden)
        lists.installLive([(pal.uniqueIdentifier, .hidden), (sol.uniqueIdentifier, .hidden)])
        let cache = MenuBarItemImageCache(screenIsLocked: { false })
        cache.appState = lists.appState

        #expect(cache.concealedPrewarm().sectionItems(.hidden)?.isEmpty == true, "Hidden is locked")
        #expect(cache.concealedPrewarm().hasLockedSections())
        lists.gate.installSectionGrants(lists.gate.grant(), for: [.hidden])
        #expect(cache.concealedPrewarm().sectionItems(.hidden)?.map(\.uniqueIdentifier) == [pal, sol].map(\.uniqueIdentifier))
        #expect(!cache.concealedPrewarm().hasLockedSections())
    }

    @Test("The result tallies what the prewarm lists and says a section was locked, with no count or name of it")
    func resultSaysASectionWasLocked() async throws {
        let sol = CaptureWorld.makeItem("Sol", x: 1000, windowID: 101)
        let prewarm = RevealCapturePrewarm(
            slot: RevealCaptureSlot(),
            isLocked: { _ in false },
            mayReveal: { true },
            sectionItems: { $0 == .hidden ? [sol] : [] },
            displayID: { 42 },
            isNativeOverflowActive: { _ in false },
            cachedImage: { _ in nil },
            wouldAttemptCapture: { _ in true },
            forgetFailures: { _ in },
            captureSection: { items, _ in items },
            save: {},
            retakeLedger: nil,
            hasLockedSections: { true }
        )
        let result = try #require(await prewarm.captureHiddenItems(retakingAll: false))
        #expect(result.total == 1 && result.missing.count == 1 && result.hasLockedSections, "\(result)")
    }

    @Test("The button says to unlock first, and drops a name a lock now covers")
    func buttonSaysToUnlockAndRechecks() {
        let unlock = String(localized: "Unlock your locked sections first to capture their items.")
        var result = HiddenItemCaptureResult(captured: 1, total: 2, missing: [.init(name: "Sol", ids: ["sol"])])
        #expect(!HiddenItemCaptureButton.message(for: result, isScreened: { _ in false }).contains(unlock))

        result.hasLockedSections = true
        let locked = HiddenItemCaptureButton.message(for: result, lockedNow: true, isScreened: { _ in false })
        #expect(locked.contains("Sol") && locked.hasSuffix(unlock), "the tally is of open items")
        let relocked = HiddenItemCaptureButton.message(for: result, lockedNow: true, isScreened: { $0 == "sol" })
        #expect(!relocked.contains("Sol") && relocked.hasSuffix(unlock), "a lock that came on after the tally")
        #expect(HiddenItemCaptureButton.message(for: HiddenItemCaptureResult(captured: 0, total: 0, missing: []), lockedNow: true) == unlock)
    }

    // MARK: A host's own Unlock (#499)

    private static let other = CaptureWorld.makeItem("Other", x: 1300, windowID: 104, owner: "com.example.other")
    private static let other2 = CaptureWorld.makeItem("Other2", x: 1400, windowID: 105, owner: "com.example.other")

    /// Hidden and Always Hidden locked, the assignment saved, Hidden open globally when asked, and host A open with its own
    /// grants. The clock is the test's.
    private func hostWorld(
        _ assignment: [String: MenuBarSectionName],
        extra: [MenuBarItem],
        hiddenOpen: Bool,
        granting sections: [MenuBarSectionName],
        gated: Bool = false
    ) throws -> (CaptureWorld, RevealingSectionController, RevealGate, RevealLockClock, UUID) {
        let world = try CaptureWorld(gated: gated, extra: extra)
        let defaults = try RevealLockFixture.defaults(), clock = RevealLockClock(), host = UUID()
        let gate = RevealLockFixture.gate(RevealLockScript(), clock, defaults, locking: [.hidden, .alwaysHidden])
        RevealLockFixture.assign(assignment, in: defaults)
        if hiddenOpen { gate.installSectionGrants(gate.grant(), for: [.hidden]) }
        world.appState.menuBarManager.revealGate = gate
        gate.presentationOpened(host)
        grant(sections, in: host, on: gate)
        return (world, RevealingSectionController(itemManager: world.appState.itemManager), gate, clock, host)
    }

    private func grant(_ sections: [MenuBarSectionName], in host: UUID, on gate: RevealGate) {
        let grant = gate.grant(exactDeadline: gate.currentUptime() + .seconds(300), epoch: gate.settings.epoch, isAuthenticated: true)
        gate.presentations.install(grant, for: sections, in: host, opening: gate.presentations.opening(of: host) ?? 0)
    }

    /// Fresh (K) in globally open Hidden, its app's Stale in locked Always Hidden, so only A's Always Hidden grant leases
    /// it; Other and Other2 on an owner with nothing locked.
    private func mixedWorld(gated: Bool) throws -> (CaptureWorld, RevealingSectionController, RevealGate, RevealLockClock, UUID) {
        let assignment = [CaptureWorld.makeItem("Fresh", x: 1000, windowID: 101).uniqueIdentifier: MenuBarSectionName.hidden,
                          CaptureWorld.makeItem("Stale", x: 1200, windowID: 103).uniqueIdentifier: .alwaysHidden]
        return try hostWorld(assignment, extra: [Self.other, Self.other2], hiddenOpen: true, granting: [.alwaysHidden], gated: gated)
    }

    /// Waits a bounded while for the reader's strip read, where a gated world pauses; false if the pass never got there.
    private func stripRead(_ world: CaptureWorld) async -> Bool {
        for _ in 0 ..< 200 {
            if await world.reader.captures.contains(.strip) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    /// Closes the host, opens it again under the same id and unlocks Always Hidden in the new opening.
    private func reopen(_ host: UUID, on gate: RevealGate) {
        gate.presentationClosed(host)
        gate.presentationOpened(host)
        grant([.alwaysHidden], in: host, on: gate)
    }

    @Test("A host closed and opened again during the screenshot publishes only the batch's open item, and the pass stops")
    func mixedBatchClosedDuringTheScreenshot() async throws {
        let (world, controller, gate, _, host) = try mixedWorld(gated: true)
        let pressed = try #require(RevealGate.CaptureHost.pressing(host, in: gate))
        let key = world.fresh.uniqueIdentifier
        let pass = Task { await capture([world.fresh, Self.other], then: [[Self.other2]], in: world, controller: controller, host: pressed) }
        let arrived = await stripRead(world), lease = gate.presentations.captureLease
        reopen(host, on: gate)
        await world.gate.release()
        _ = await pass.value
        #expect(arrived && lease.map { !gate.isCaptureLeased(key, by: $0) } == true, "the reopen ended the batch's lease")
        #expect(gate.isCapturable(key, in: host) && !gate.isScreened(key), "though the new opening covers the item")

        #expect(world.cache.capturesByTag[world.fresh.tag] == nil, "the leased item's pixels are discarded (M40, M41)")
        #expect(world.cache.capturesByTag[Self.other.tag] != nil, "the open item publishes")
        #expect(!controller.revealed.contains(Self.other2.uniqueIdentifier), "the next batch isn't revealed (M34)")
    }

    @Test("A host closed and opened again while the batch settles keeps the leased item out of the screenshot")
    func mixedBatchClosedWhileSettling() async throws {
        let (world, controller, gate, _, host) = try mixedWorld(gated: false)
        var reopened = false
        await capture([world.fresh, Self.other], in: world, controller: controller, host: RevealGate.CaptureHost.pressing(host, in: gate)) {
            guard !reopened else { return }
            reopened = true
            self.reopen(host, on: gate)
        }
        #expect(gate.isCapturable(world.fresh.uniqueIdentifier, in: host))
        #expect(await world.reader.validatedTags == [Self.other.tag], "M39")
    }

    @Test("A refused mint leaves concealed what needed a lease, and reveals what didn't")
    func refusedMintRevealsOnlyWhatNeedsNone() async throws {
        let (world, controller, gate, _, host) = try mixedWorld(gated: false)
        let pressed = try #require(RevealGate.CaptureHost.pressing(host, in: gate))
        try #require(gate.beginCaptureLease([world.fresh.uniqueIdentifier], for: pressed, isSettingsProcess: false) != nil)
        let reached = await capture([world.fresh, Self.other], in: world, controller: controller, host: pressed)
        #expect(controller.revealed == [Self.other.uniqueIdentifier] && reached.map(\.tag) == [Self.other.tag], "M38")
    }

    @Test("Admit and commit keep a leased pair only on the very lease that admitted it")
    func pairsNeedTheirOwnLease() throws {
        let (world, _, gate, _, host) = try mixedWorld(gated: false)
        let pressed = try #require(RevealGate.CaptureHost.pressing(host, in: gate))
        let lease = try #require(gate.beginCaptureLease([world.fresh.uniqueIdentifier], for: pressed, isSettingsProcess: false))
        let stale = RevealGate.CaptureLease(id: lease.id &+ 1, host: host, keys: lease.keys, deadline: lease.deadline)
        let pairs: RevealCaptureSession.RevealedPairs = [(world.fresh, world.fresh), (Self.other, Self.other)]
        #expect(MenuBarItemImageCache.unscreened(pairs, by: gate, lease: lease).count == 2)
        #expect(MenuBarItemImageCache.unscreened(pairs, by: gate, lease: stale).map(\.live.tag) == [Self.other.tag], "M20")
    }

    enum Remap: CaseIterable, Sendable {
        /// Item-0, unassigned, is covered by the host's Hidden grant.
        case covered
        /// The lease runs out by its cap during the screenshot, no wake-up run; Item-0 stays covered.
        case capped
        /// Item-0 sits in locked Always Hidden, which the host hasn't opened.
        case liveLocked
    }

    @Test("A leased request answered by another live item is kept only while the lease lasts and the live item is the host's", arguments: Remap.allCases)
    func remappedPair(_ remap: Remap) async throws {
        let requested = CaptureWorld.makeItem("Item-1", x: 1300, windowID: 106, owner: "com.example.remap")
        let live = CaptureWorld.makeItem("Item-0", x: 1300, windowID: 107, owner: "com.example.remap")
        var assignment = [requested.uniqueIdentifier: MenuBarSectionName.hidden]
        if remap == .liveLocked {
            assignment[live.uniqueIdentifier] = .alwaysHidden
            assignment["com.example.remap:Shown"] = .visible
        }
        let (world, controller, gate, clock, host) = try hostWorld(assignment, extra: [live], hiddenOpen: false, granting: [.hidden], gated: remap == .capped)
        let pressed = RevealGate.CaptureHost.pressing(host, in: gate)
        let pass = Task { await capture([requested], in: world, controller: controller, host: pressed, live: { _ in live }) }
        var arrived = false, stored = false, lapsed = false
        if remap == .capped {
            arrived = await stripRead(world)
            stored = gate.presentations.captureLease?.keys.contains(SectionLayoutRecord.key(requested.uniqueIdentifier)) == true
            clock.advance(Constants.MenuBarTuning.revealCaptureLeaseCap)
            lapsed = gate.presentations.captureLease != nil && !gate.isCaptureLeased(requested.uniqueIdentifier)
        }
        await world.gate.release()
        _ = await pass.value
        #expect(remap != .capped || (arrived && stored && lapsed), "the cap passed at the strip read, the lease stored and unread")
        #expect(gate.isCapturable(live.uniqueIdentifier, in: host) == (remap != .liveLocked))
        #expect((world.cache.capturesByTag[requested.tag] != nil) == (remap == .covered), "M16, M40, M42, M43")
    }

    @Test("A host's prewarm lists only what its own Unlock can lease, says it left items out, and goes by its own lock")
    func hostPrewarmListsWhatItCanLease() throws {
        let lists = try RevealLockListsWorld(locking: [.hidden, .alwaysHidden])
        let kay = RevealLockListsWorld.item(app: "Kay", "Kay"), pal = RevealLockListsWorld.item(app: "Pal", "Pal")
        lists.world.seat([kay, pal], in: .hidden)
        lists.installLive([(kay.uniqueIdentifier, .hidden), (pal.uniqueIdentifier, .hidden), ("com.example.Kay:Sib", .alwaysHidden)])
        let cache = MenuBarItemImageCache(screenIsLocked: { false })
        cache.appState = lists.appState
        let host = UUID()
        lists.gate.presentationOpened(host)
        grant([.hidden], in: host, on: lists.gate)
        let prewarm = cache.concealedPrewarm(host: RevealGate.CaptureHost.pressing(host, in: lists.gate))
        #expect(prewarm.sectionItems(.hidden)?.map(\.uniqueIdentifier) == [pal.uniqueIdentifier], "Kay's app is also behind Always Hidden (M44)")
        #expect(prewarm.hasLeftOutItems() && prewarm.hasLockedSections())

        grant([.hidden, .alwaysHidden], in: host, on: lists.gate)
        #expect(prewarm.sectionItems(.hidden)?.count == 2 && !prewarm.hasLeftOutItems())
        #expect(!prewarm.hasLockedSections() && cache.concealedPrewarm().hasLockedSections(), "by the host's own lock (M45)")
    }
}
