//
//  UnderTheNotchMoveTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import NotchCore
import Observation
import Testing
@testable import Thaw

/// The app glue of NS-SURF-019's page on the real seams (plan §2, §3, §9): the presence, the reveal gate with a spy
/// evaluator, the layout record, groups, `canAssign`, the image cache, the suite's permission closures and the press
/// task locals. Move to Hidden is offered only when it hides the row's item alone, and checked again at the click on the
/// real fresh read; nothing asks, captures or presses.
@MainActor
@Suite(.serialized, .scratchDefaults, .timeLimit(.minutes(1)))
final class UnderTheNotchMoveTests {
    static let chevron = CGRect(x: 995, y: 1, width: 18, height: 30)
    static let cKey = ItemKey("status:com.example.c::C")
    static let bKey = ItemKey("status:com.example.b::B")

    @MainActor
    final class Calls {
        var moved: [[MenuBarItem]] = []
        var pressed = 0
        var asked: [NotchPermission] = []
        var read: [NotchPermission] = []
        var notices = 0
        var lines: [String] = []
    }

    let calls = Calls()
    let script = RevealLockScript()
    let clock = RevealLockClock()
    let defaults: UserDefaults
    let appState = AppState()
    let gate: RevealGate
    let controller = RecordingSectionController()
    let suite: NotchSuiteController
    let main: CGDirectDisplayID
    let directory = FileManager.default.temporaryDirectory.appending(path: "UnderTheNotchMoveTests-\(UUID().uuidString)")
    let store: MechanismPositionStore
    let savedSink = UnderTheNotchRules.logSink
    let savedBarDrawn = NotchSuiteController.underTheNotchBarDrawn

    /// C: an app's one item, folded left of the », keyed by the order table's one key for it (#143).
    let c: MenuBarItem
    /// B: another app's one item.
    let b: MenuBarItem

    init() throws {
        main = CGMainDisplayID()
        try #require(CGDisplayBounds(main).contains(CGPoint(x: 864, y: 1)), "the main display holds the bar's middle")
        defaults = try RevealLockFixture.defaults()
        gate = RevealLockFixture.gate(script, clock, defaults, locking: [])
        store = UnderTheNotchPresenceTests.store(in: directory)
        c = Self.named(.string("com.example.c"), pid: 22, x: 960)
        b = Self.named(.string("com.example.b"), pid: 21, x: 1300)
        suite = NotchSuiteController(
            settings: NotchSettings(store: defaults),
            safeMode: NotchSafeMode(store: defaults, launchID: UUID().uuidString),
            modules: [],
            usesSystemPermissions: false
        )
        appState.menuBarManager.sectionController = controller
        appState.menuBarManager.revealGate = gate
        gate.attach(appState.menuBarManager)
        let calls = calls
        gate.notify = { _ in calls.notices += 1 }
        suite.appState = appState
        let main = main
        suite.underTheNotch.mainDisplayID = { main }
        let store = store
        suite.underTheNotch.store = { store }
        suite.permissionStatus = { calls.read.append($0); return .denied }
        suite.requestPermission = { calls.asked.append($0); return false }
        UnderTheNotchRules.logSink = { calls.lines.append($0) }
        NotchSuiteController.underTheNotchBarDrawn = { _ in true }
        seat([c, b])
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    private func restore() {
        UnderTheNotchRules.logSink = savedSink
        NotchSuiteController.underTheNotchBarDrawn = savedBarDrawn
    }

    static func named(_ namespace: MenuBarItemTag.Namespace, title: String = "Item-0", pid: pid_t, x: CGFloat) -> MenuBarItem {
        let windowID = MenuBarItemAXProvider.syntheticWindowID(namespace: namespace, title: title, instanceIndex: 0)
        return MenuBarItem(
            tag: MenuBarItemTag(namespace: namespace, title: title, windowID: windowID, instanceIndex: 0),
            windowID: windowID, ownerPID: pid, sourcePID: nil,
            bounds: CGRect(x: x, y: 0, width: 32, height: 24), title: title, isOnScreen: true
        )
    }

    private static func entry(pid: pid_t, x: CGFloat, bundle: String, index: Int) -> DrawnItem {
        DrawnItem(kind: .statusItem, frame: CGRect(x: x, y: 0, width: 32, height: 33), ownerPID: pid, bundleID: bundle, childIndex: index)
    }

    /// C folded left of the », B drawn right of it, and the Clock.
    static func bar(_ extra: [DrawnItem] = []) -> MenuBarSnapshot {
        MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1728, height: 33), items: [
            entry(pid: 22, x: 960, bundle: "com.example.c", index: 0),
            DrawnItem(kind: .overflowIndicator, frame: chevron, ownerPID: 1, identifier: ItemResolver.overflowIndicatorIdentifier, childIndex: 1),
            entry(pid: 21, x: 1300, bundle: "com.example.b", index: 2),
            DrawnItem(kind: .systemItem, frame: CGRect(x: 1557, y: 0, width: 151, height: 33), ownerPID: 1, identifier: "com.apple.menuextra.clock", childIndex: 3),
        ] + extra)
    }

    static func table(_ extra: [String: Double] = [:]) -> PositionTable {
        PositionTable(raw: ["module:Clock": .real(0), "status:com.example.c::C": .real(2001.5)].merging(extra.mapValues { .real($0) }) { first, _ in first })
    }

    private func seat(_ visible: [MenuBarItem], record: [String: MenuBarSectionName]? = nil) {
        var cache = MenuBarItemCache(displayID: main)
        cache[.visible] = visible
        appState.itemManager.itemCache = cache
        for item in visible { controller.itemSections[item.uniqueIdentifier] = .visible }
        assign(record ?? Dictionary(uniqueKeysWithValues: visible.map { ($0.uniqueIdentifier, .visible) }))
    }

    /// The record both ways it's read: the controller's (the move's plan) and the saved one (the lock's screening).
    private func assign(_ record: [String: MenuBarSectionName]) {
        RevealLockFixture.assign(record, in: defaults)
        controller.sectionAssignment = Dictionary(uniqueKeysWithValues: record.map { (SectionLayoutRecord.key($0.key), $0.value) })
    }

    /// The main display's current listing: C keyed by its key, and B too when asked.
    private func fold(_ matches: [String: FoldedMatch]? = nil) {
        appState.nativeOverflowPresence.refresh(displays: [main]) { _ in .active(controls: []) }
        appState.nativeOverflowPresence.setListingForTesting(.current(matches: matches ?? [c.canonicalIdentifier: .key(Self.cKey)], unnamed: 0), on: main)
    }

    private func facts(_ item: MenuBarItem) -> UnderTheNotchRules.MoveFacts {
        NotchSuiteController.underTheNotchMoveFacts(for: item, appState: appState, mainDisplayID: main)
    }

    /// The click, on the fresh read given, with the presses and the evaluator watched.
    @discardableResult
    private func click(_ item: MenuBarItem, fresh: MenuBarSnapshot = bar(), table: PositionTable = table()) async -> Bool {
        let calls = calls
        let store = store
        let appState = appState
        let main = main
        return await ConcealedPress.$own.withValue({ _ in calls.pressed += 1; return true }) {
            await ConcealedPress.$hosted.withValue({ _ in calls.pressed += 1; return true }) {
                await NativeOverflowSignals.$freshInputs.withValue({ (store, fresh, table) }) {
                    await NotchSuiteController.moveUnderTheNotchItemToHidden(item, appState: appState, mainDisplayID: main) { calls.moved.append($0) }
                }
            }
        }
    }

    private func expectNothingAskedOrPressed(_ comment: Comment? = nil) {
        #expect(calls.pressed == 0, "nothing pressed")
        #expect(script.asked == 0, "the gate's evaluator never called")
        #expect(calls.notices == 0, "no lock notice")
        #expect(calls.asked.isEmpty, "no permission asked")
    }

    // MARK: The offer

    @Test("A single-item app's current keyed fold is offered, and its click moves only it on the real fresh read")
    func aSingleItemAppMoves() async {
        defer { restore() }
        fold([c.canonicalIdentifier: .key(Self.cKey), b.canonicalIdentifier: .key(Self.bKey)])
        #expect(UnderTheNotchRules.offersMove(facts(c)))
        #expect(suite.underTheNotchOffersMove(c))
        #expect(await click(c))
        #expect(calls.moved.map { $0.map(\.uniqueIdentifier) } == [[c.uniqueIdentifier]], "only the row's item")
        expectNothingAskedOrPressed()
    }

    @Test("A drawn, unassigned sibling of the same app: no move")
    func anUnassignedSibling() {
        defer { restore() }
        let sibling = Self.named(.string("com.example.c"), title: "Other", pid: 22, x: 1400)
        seat([c, b, sibling], record: [c.uniqueIdentifier: .visible, b.uniqueIdentifier: .visible])
        fold()
        #expect(!facts(c).concealsAlone)
        #expect(!suite.underTheNotchOffersMove(c))
    }

    @Test("A sibling assigned to Visible, or a second fold of the app: no move")
    func aSiblingInVisible() {
        defer { restore() }
        let sibling = Self.named(.string("com.example.c"), title: "Other", pid: 22, x: 940)
        seat([c, b, sibling])
        fold()
        #expect(!facts(c).concealsAlone)
        fold([c.canonicalIdentifier: .key(Self.cKey), sibling.canonicalIdentifier: .key(ItemKey("status:com.example.c::Other"))])
        #expect(!suite.underTheNotchOffersMove(c))
        #expect(!suite.underTheNotchOffersMove(sibling))
    }

    @Test("A protected system item offers no move, even with the experimental switch on")
    func aProtectedItem() throws {
        defer { restore() }
        let clockItem = LayoutEditorWorld.item(.clock)
        seat([clockItem, b])
        try #require(appState.settings.layout.enableExperimentalSystemItemHiding, "Standard hiding: the switch is on")
        fold([clockItem.canonicalIdentifier: .key(ItemKey("module:Clock"))])
        #expect(!facts(clockItem).canAssign)
        #expect(!suite.underTheNotchOffersMove(clockItem))
    }

    @Test("A grouped fold offers no move, and a group formed after the offer refuses at the click")
    func groups() async throws {
        defer { restore() }
        fold()
        #expect(suite.underTheNotchOffersMove(c))
        try #require(appState.itemGroupManager.createGroup(name: "Duo", items: [c, b]) != nil)
        #expect(facts(c).isGrouped)
        #expect(!suite.underTheNotchOffersMove(c))
        #expect(!(await click(c)))
        #expect(calls.moved.isEmpty)
    }

    @Test("A kept stale row, a process-only row, or a bar that isn't drawn: no move")
    func noMoveWithoutCurrentEvidence() {
        defer { restore() }
        appState.nativeOverflowPresence.refresh(displays: [main]) { _ in .active(controls: []) }
        appState.nativeOverflowPresence.setListingForTesting(.unavailable(stale: [c.canonicalIdentifier: .key(Self.cKey)], failures: 1, unnamed: 0), on: main)
        #expect(appState.nativeOverflowPresence.matches(on: main).count == 1, "still shown")
        #expect(!suite.underTheNotchOffersMove(c), "stale")
        fold([c.canonicalIdentifier: .processOnly])
        #expect(!suite.underTheNotchOffersMove(c), "process only")
        fold()
        NotchSuiteController.underTheNotchBarDrawn = { _ in false }
        #expect(!suite.underTheNotchOffersMove(c), "bar hidden")
    }

    // MARK: The click

    @Test("A stale match at the click isn't moved: no longer folded, under another key, or no longer Visible")
    func staleAtTheClick() async {
        defer { restore() }
        fold()
        var roomy = Self.bar()
        roomy.items[0].frame.origin.x = 1340
        #expect(!(await click(c, fresh: roomy)), "no longer folded")
        #expect(!(await click(c, table: Self.table(["status:com.example.c::C2": 2033.5]))), "another key")
        controller.itemSections[c.uniqueIdentifier] = .hidden
        #expect(!(await click(c)), "no longer Visible")
        #expect(calls.moved.isEmpty)
        expectNothingAskedOrPressed()
    }

    @Test("A lock turned on between the offer and the click raises no dialog: into a locked Hidden it still moves")
    func aLockAfterTheOfferMoves() async {
        defer { restore() }
        fold()
        #expect(suite.underTheNotchOffersMove(c))
        gate.setLock(true, .hidden)
        #expect(await click(c), "nothing is taken out of a locked section")
        #expect(calls.moved.count == 1)
        expectNothingAskedOrPressed()
    }

    /// The refusal here is the record's: once C is assigned to Always Hidden, moving it conceals nothing new
    /// (concealsAlone), so the click refuses before the lock's own check; the lock turned on with it raises nothing.
    @Test("A record change between the offer and the click refuses on the record; the lock with it raises no dialog")
    func aRecordChangeAfterTheOfferRefuses() async {
        defer { restore() }
        fold()
        #expect(suite.underTheNotchOffersMove(c))
        // Another process assigns it to Always Hidden and turns that lock on: the row is screened now.
        assign([c.uniqueIdentifier: .alwaysHidden, b.uniqueIdentifier: .visible])
        gate.setLock(true, .alwaysHidden)
        #expect(gate.isScreened(c.uniqueIdentifier))
        #expect(!facts(c).concealsAlone, "what refuses")
        #expect(!(await click(c)))
        #expect(calls.moved.isEmpty)
        expectNothingAskedOrPressed()
    }

    @Test("A second click while the first one's read runs moves nothing: the item moves once")
    func aDoubleClickMovesOnce() async {
        defer { restore() }
        fold()
        let calls = calls
        let suite = suite
        let c = c
        let store = store
        let gate = Calls()
        let reads = Calls()
        let fresh = Self.bar()
        let table = Self.table()
        let moves: (Bool, Bool) = await NativeOverflowSignals.$freshInputs.withValue({
            reads.notices += 1
            while gate.notices == 0 { try? await Task.sleep(for: .milliseconds(5)) }
            return (store, fresh, table)
        }) {
            let first = Task { await suite.moveUnderTheNotchItemToHidden(c) { calls.moved.append($0) } }
            for _ in 0 ..< 200 where reads.notices == 0 {
                try? await Task.sleep(for: .milliseconds(5))
            }
            let second = Task { await suite.moveUnderTheNotchItemToHidden(c) { calls.moved.append($0) } }
            for _ in 0 ..< 10 { await Task.yield() }
            gate.notices = 1
            return await (first.value, second.value)
        }
        #expect(moves == (true, false))
        #expect(calls.moved.count == 1)
        #expect(suite.underTheNotch.moving.isEmpty, "free again once it ends")
    }

    @Test("The item moved is the one Visible holds after the read: found again by its identity, refused once it's gone")
    func theItemIsFoundAgain() async {
        defer { restore() }
        fold()
        let appState = appState
        let main = main
        let store = store
        let calls = calls
        let fresh = Self.bar()
        let table = Self.table()
        // While the read runs, the cache is republished: the same item, with a new window.
        let replaced = MenuBarItem(
            tag: c.tag, windowID: c.windowID + 1000, ownerPID: c.ownerPID, sourcePID: nil,
            bounds: c.bounds.offsetBy(dx: 4, dy: 0), title: c.title, isOnScreen: true
        )
        let b = b
        var cache = MenuBarItemCache(displayID: main)
        cache[.visible] = [replaced, b]
        let republished = cache
        await NativeOverflowSignals.$freshInputs.withValue({
            appState.itemManager.itemCache = republished
            return (store, fresh, table)
        }) {
            #expect(await NotchSuiteController.moveUnderTheNotchItemToHidden(c, appState: appState, mainDisplayID: main) { calls.moved.append($0) })
        }
        #expect(calls.moved.map { $0.map(\.windowID) } == [[replaced.windowID]], "the item as it is now")
        // Gone from Visible while the read runs.
        seat([c, b])
        var without = MenuBarItemCache(displayID: main)
        without[.visible] = [b]
        let emptied = without
        await NativeOverflowSignals.$freshInputs.withValue({
            appState.itemManager.itemCache = emptied
            return (store, fresh, table)
        }) {
            #expect(!(await NotchSuiteController.moveUnderTheNotchItemToHidden(c, appState: appState, mainDisplayID: main) { calls.moved.append($0) }))
        }
        #expect(calls.moved.count == 1)
    }

    // MARK: Nothing asked, captured or pressed

    @Test("The page's paths never ask for a permission, never make Rebrab a capture consumer, and only read the grant")
    func neverAsksOrCaptures() async {
        defer { restore() }
        fold()
        let cache = appState.imageCache
        let loaded = cache.hasLoadedFromDisk
        let consumer = cache.hasVisibleCaptureConsumer()
        suite.settings.showsUnderTheNotch = true
        _ = suite.underTheNotchContent(displayID: main, read: suite.requestUnderTheNotchRead())
        _ = suite.underTheNotchPicture(for: c, granted: suite.underTheNotchPictureGranted())
        let calls = calls
        suite.permissionStatus = { calls.read.append($0); return .granted }
        _ = suite.underTheNotchPicture(for: c, granted: suite.underTheNotchPictureGranted())
        suite.permissionStatus = { calls.read.append($0); return .denied }
        _ = suite.underTheNotchPicture(for: c, granted: suite.underTheNotchPictureGranted())
        _ = suite.underTheNotchOffersMove(c)
        await click(c)
        #expect(cache.hasLoadedFromDisk == loaded)
        #expect(cache.hasVisibleCaptureConsumer() == consumer)
        #expect(calls.read.allSatisfy { $0 == .screenRecording } && calls.read.count == 3, "the grant read on each show")
        expectNothingAskedOrPressed()
    }

    // MARK: Pictures (§2)

    private func capture() throws -> MenuBarItemGlyphCapture {
        let context = try #require(CGContext(
            data: nil, width: 20, height: 18, bitsPerComponent: 8, bytesPerRow: 80,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 4, y: 4, width: 12, height: 10))
        return try MenuBarItemGlyphCapture(cgImage: #require(context.makeImage()), scale: 1)
    }

    private func picture(_ item: MenuBarItem) -> MenuBarItemGlyphCapture? {
        suite.underTheNotchPicture(for: item, granted: suite.underTheNotchPictureGranted())
    }

    /// The cache holds a picture of C, stable, and of B, occasional.
    private func seedPictures() throws -> MenuBarItemGlyphCapture {
        let picture = try capture()
        appState.imageCache.replaceCaptures(with: [c.tag: picture, b.tag: picture])
        let index = appState.imageCache.volatilityIndex
        for _ in 0 ..< MenuBarItemVolatilityIndex.Thresholds.stableStreak {
            index.record(tag: c.tag, changed: false)
        }
        for step in 0 ..< MenuBarItemVolatilityIndex.Thresholds.minimumObservations {
            index.record(tag: b.tag, changed: step == 0)
        }
        #expect(index.volatility(of: c.tag) == .stable)
        #expect(index.volatility(of: b.tag) == .occasional)
        return picture
    }

    @Test("A picture only with the grant and for a stable item; a revocation drops it at the next read")
    func pictures() throws {
        defer { restore() }
        let picture = try seedPictures()
        #expect(self.picture(c) == nil, "no grant, though the cache has one")
        suite.permissionStatus = { _ in .granted }
        #expect(self.picture(c)?.cgImage === picture.cgImage)
        #expect(self.picture(b) == nil, "occasional")
        let unseen = Self.named(.string("com.example.d"), pid: 23, x: 900)
        #expect(self.picture(unseen) == nil, "none cached, unknown")
        suite.permissionStatus = { _ in .denied }
        #expect(self.picture(c) == nil, "revoked: gone at the next read")
    }

    /// Nothing observes a revocation itself (the app's grant stops polling once granted): the page's body depends on the
    /// presence, so its next update recomputes the body, and that recompute reads the grant again.
    @Test("After a revocation, the page's next presence update redraws it, and the redraw has no picture")
    func aRevocationGoesAtTheNextRecompute() async throws {
        defer { restore() }
        _ = try seedPictures()
        fold()
        suite.permissionStatus = { _ in .granted }
        let fired = Calls()
        let shown = withObservationTracking {
            _ = suite.underTheNotchContent(displayID: main, read: .asked(0))
            return picture(c)
        } onChange: {
            Task { @MainActor in fired.notices += 1 }
        }
        #expect(shown != nil)
        suite.permissionStatus = { _ in .denied }
        appState.nativeOverflowPresence.setListingForTesting(.current(matches: [c.canonicalIdentifier: .key(Self.cKey)], unnamed: 1), on: main)
        await RevealLockFixture.yield { fired.notices > 0 }
        #expect(fired.notices > 0, "the presence update redraws the page")
        #expect(picture(c) == nil, "and the redraw has no picture")
    }

    // MARK: Screening, live (§1)

    private func redraws(_ change: () async -> Void) async -> Bool {
        let fired = Calls()
        withObservationTracking {
            _ = suite.underTheNotchContent(displayID: main, read: .asked(0))
        } onChange: {
            Task { @MainActor in fired.notices += 1 }
        }
        await change()
        await RevealLockFixture.yield { fired.notices > 0 }
        return fired.notices > 0
    }

    private func shownRows() -> [String] {
        guard case let .rows(rows, _) = suite.underTheNotchContent(displayID: main, read: .asked(0)) else { return [] }
        return rows.map(\.id)
    }

    @Test("With the page open, each lock turned on, and each one's grant running out, redraws it and screens the row")
    func screeningIsLive() async {
        defer { restore() }
        let always = Self.named(.string("com.example.e"), pid: 24, x: 940)
        seat([c, b, always], record: [c.uniqueIdentifier: .hidden, b.uniqueIdentifier: .visible, always.uniqueIdentifier: .alwaysHidden])
        fold([c.canonicalIdentifier: .key(Self.cKey), always.canonicalIdentifier: .key(ItemKey("status:com.example.e::E"))])
        #expect(Set(shownRows()) == [c.canonicalIdentifier, always.canonicalIdentifier])
        #expect(await redraws { gate.setLock(true, .hidden) }, "the Hidden lock")
        #expect(shownRows() == [always.canonicalIdentifier])
        #expect(await redraws { gate.setLock(true, .alwaysHidden) }, "the Always Hidden lock")
        #expect(shownRows().isEmpty)
        #expect(await gate.unlocking([.hidden, .alwaysHidden], origin: .request), "the person's own grant")
        #expect(Set(shownRows()) == [c.canonicalIdentifier, always.canonicalIdentifier])
        #expect(await redraws {
            clock.advance(.seconds(3600))
            gate.expire()
        }, "the grants running out")
        #expect(shownRows().isEmpty)
    }

    // MARK: The page's read and its logs

    @Test("Opening reads once, through the real listingInputs; the content then follows the presence")
    func theReadIsCounted() async {
        defer { restore() }
        appState.nativeOverflowPresence.refresh(displays: [main]) { _ in .inactive }
        let reads = Calls()
        let bar = Self.bar()
        let table = Self.table()
        await NativeOverflowSignals.$listingInputs.withValue({ _ in
            reads.notices += 1
            return (bar, table)
        }) {
            let asked = suite.requestUnderTheNotchRead()
            #expect(asked.askedAt != nil)
            #expect(state(asked) == 5, "loading")
            await settle()
            #expect(reads.notices == 1, "one page-initiated read")
            #expect(state(asked) == 6, "C's fold, under a cached inactive answer")
        }
    }

    // MARK: State 4's evidence, per display (round 1, items 1 to 4)

    private func state(_ read: UnderTheNotchRules.PageRead) -> Int {
        suite.underTheNotchContent(displayID: main, read: read).state
    }

    private func settle() async {
        for _ in 0 ..< 200 where appState.nativeOverflowPresence.isListing {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// The page's read on bar, every display's answer inactive but those in `overflowDisplays`.
    private func open(on bar: MenuBarSnapshot, displays: Set<CGDirectDisplayID>? = nil) async -> UnderTheNotchRules.PageRead {
        let displays = displays ?? [main]
        suite.underTheNotch.displays = { displays }
        appState.nativeOverflowPresence.refresh(displays: displays) { _ in .inactive }
        let table = Self.table()
        return await NativeOverflowSignals.$listingInputs.withValue({ _ in (bar, table) }) {
            let read = suite.requestUnderTheNotchRead()
            await settle()
            return read
        }
    }

    /// No » and C drawn right of where it was: nothing folded.
    private static func roomyBar() -> MenuBarSnapshot {
        var roomy = bar()
        roomy.items[0].frame.origin.x = 1340
        roomy.items.remove(at: 1)
        return roomy
    }

    @Test("C found under an inactive answer, then a refresh that still says inactive: the rows stay, never state 4")
    func aFoldOutlivesARefresh() async {
        defer { restore() }
        let read = await open(on: Self.bar())
        #expect(shownRows(read) == [c.canonicalIdentifier])
        appState.nativeOverflowPresence.refresh(displays: [main]) { _ in .inactive }
        #expect(state(read) == 6, "still C's fold")
        #expect(shownRows(read) == [c.canonicalIdentifier])
    }

    @Test("With two displays, a later listing made for the other one's overflow keeps the main display's state 4")
    func anotherDisplaysListingKeepsStateFour() async {
        defer { restore() }
        let other: CGDirectDisplayID = 0x7FFF_0002
        controller.overflowDisplays = [other]
        let read = await open(on: Self.roomyBar(), displays: [main, other])
        #expect(appState.nativeOverflowPresence.isPresent(on: other), "the other display's overflow shows")
        #expect(state(read) == 4)
        let roomy = Self.roomyBar()
        let table = Self.table()
        await NativeOverflowSignals.$listingInputs.withValue({ _ in (roomy, table) }) {
            appState.nativeOverflowPresence.list(appState.itemManager.managedItems(for: .visible), store: store)
            await settle()
        }
        #expect(state(read) == 4, "the main display, still covered, read again")
        #expect(!appState.nativeOverflowPresence.hasCurrentRead(of: other, since: read.askedAt ?? 0), "not read there")
    }

    @Test("A current state 4, then a display change or a stand-down (invalidate): state 8, never 4")
    func invalidateEndsStateFour() async {
        defer { restore() }
        let read = await open(on: Self.roomyBar())
        #expect(state(read) == 4)
        appState.nativeOverflowPresence.invalidate()
        #expect([5, 8].contains(state(read)))
        #expect(state(read) != 4)
    }

    @Test("Without a position store the page shows state 8, not loading")
    func noStoreIsCantRead() {
        defer { restore() }
        suite.underTheNotch.store = { nil }
        // No answer yet either: without the rule, the page would read as loading for good.
        #expect(appState.nativeOverflowPresence.answer(on: main) == nil)
        let read = suite.requestUnderTheNotchRead()
        #expect(read == .unavailable)
        #expect(state(read) == 8)
    }

    @Test("A failed listing after a current one with an unnamed fold still shows the count beside the kept row")
    func aFailureKeepsTheCount() async {
        defer { restore() }
        let read = await open(on: Self.bar([Self.entry(pid: 30, x: 920, bundle: "com.example.z", index: 4)]))
        #expect(UnderTheNotchRules.content(inputs(read)).logLine == "state 6: 1 row(s), 1 keyed, 1 more")
        await NativeOverflowSignals.$listingInputs.withValue({ _ in nil }) {
            appState.nativeOverflowPresence.list(appState.itemManager.managedItems(for: .visible), store: store)
            await settle()
        }
        #expect(appState.nativeOverflowPresence.hasFailedRead(of: main, since: read.askedAt ?? 0))
        #expect(UnderTheNotchRules.content(inputs(read)).logLine == "state 6: 1 row(s), 1 keyed, 1 more", "kept, with its count")
    }

    @Test("After the page goes, the main display isn't covered: a listing with no active display lists nothing")
    func theCoverEndsWithThePage() async {
        defer { restore() }
        _ = await open(on: Self.roomyBar())
        suite.underTheNotchDidDisappear()
        let reads = Calls()
        let roomy = Self.roomyBar()
        let table = Self.table()
        NativeOverflowSignals.$listingInputs.withValue({ _ in
            reads.notices += 1
            return (roomy, table)
        }) {
            #expect(appState.nativeOverflowPresence.list(appState.itemManager.managedItems(for: .visible), store: store) == nil)
        }
        #expect(reads.notices == 0)
    }

    private func inputs(_ read: UnderTheNotchRules.PageRead) -> UnderTheNotchRules.Inputs {
        NotchSuiteController.underTheNotchInputs(appState: appState, displayID: main, mainDisplayID: main, read: read)
    }

    private func shownRows(_ read: UnderTheNotchRules.PageRead) -> [String] {
        guard case let .rows(rows, _) = suite.underTheNotchContent(displayID: main, read: read) else { return [] }
        return rows.map(\.id)
    }

    @Test("Opening the page with the real section controller reads once and never makes the controller look")
    func theOpenReadLeavesTheControllerAlone() async throws {
        defer { restore() }
        let suiteName = "UnderTheNotchMoveTests-controller-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let real = RebrabSectionController(context: nil, hider: ListingHider(), defaults: defaults, ownBundleIDs: [])
        appState.menuBarManager.sectionController = real
        defer { appState.menuBarManager.sectionController = controller }
        suite.underTheNotch.displays = { [self.main] }
        let looks = Calls()
        let reads = Calls()
        let bar = Self.bar()
        let table = Self.table()
        let read = await NativeOverflowSignals.$barRead.withValue({ looks.notices += 1; return nil }) {
            await NativeOverflowSignals.withProbe({ _ in looks.notices += 1; return nil }) {
                await NativeOverflowSignals.$listingInputs.withValue({ _ in
                    reads.notices += 1
                    return (bar, table)
                }) {
                    let read = suite.requestUnderTheNotchRead()
                    await settle()
                    return read
                }
            }
        }
        #expect(read.askedAt != nil)
        #expect(reads.notices == 1, "one listingInputs read")
        #expect(looks.notices == 0, "no bar read or probe: filteredOverflowState never ran")
        let reported = real.overflowObservations.filters[main]?.reported ?? .unknown
        #expect(appState.nativeOverflowPresence.answer(on: main) == reported, "the controller's last report, copied")
    }

    @Test("The page's log lines carry counts and states only, never an item's identifiers, name or bundle")
    func logsCarryNoIdentifiers() async {
        defer { restore() }
        fold()
        suite.underTheNotchDidAppear()
        suite.underTheNotchDidDisappear()
        await click(c)
        controller.itemSections[c.uniqueIdentifier] = .hidden
        await click(c)
        UnderTheNotchRules.log(suite.underTheNotchContent(displayID: main, read: .asked(0)).logLine)
        #expect(!calls.lines.isEmpty)
        let forbidden = [c.canonicalIdentifier, c.uniqueIdentifier, c.tag.tagIdentifier, c.displayName, "com.example.c", "Item-0"]
        for line in calls.lines {
            for word in forbidden {
                #expect(!line.contains(word), "\(line)")
            }
        }
    }
}
