//
//  PresentationControllerTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import CoreGraphics
import MenuBarModel
import Testing

@testable import Thaw

@MainActor
private final class FakeAutohideStore: MenuBarAutohideStoring {
    var stored: Bool?
    var writeReachesPreferences = true
    var writes: [Bool] = []
    var notifications = 0

    func hidesOnDesktop() -> Bool? { stored }

    func setHidesOnDesktop(_ hidden: Bool) -> Bool {
        writes.append(hidden)
        guard writeReachesPreferences else { return false }
        stored = hidden
        notifications += 1
        return true
    }

    func notifyChanged() { notifications += 1 }
}

@MainActor
private final class FakePointer: PointerMoving {
    var canPost = true
    var start: (pointer: CGPoint, display: CGRect)? = (CGPoint(x: 800, y: 300), CGRect(x: 0, y: 0, width: 1728, height: 1117))
    var warps: [CGPoint] = []
    var moves: [CGPoint] = []
    /// Called after each posted move, so a test can change what the bar looks like partway.
    var onMove: ((Int) -> Void)?

    func pointerAndDisplay() -> (pointer: CGPoint, display: CGRect)? { start }
    func warp(to point: CGPoint) { warps.append(point) }

    func postMove(to point: CGPoint) {
        moves.append(point)
        onMove?(moves.count)
    }

    var eventCount: Int { warps.count + moves.count }
}

@MainActor
private final class FakeVisibility: MenuBarVisibilityReading {
    /// What the bar reads as on the pointer's display and on the judged one: false only on positive evidence, nil when unknown.
    var drawn: Bool? = false
    var fullScreen = false
    var pointerInTopBand = false
    /// What it reads after each pause, so the system can be made to follow late or never.
    var drawnAfterWaits: [Bool?] = []
    private(set) var reads = 0

    func isBarDrawnOnPointerDisplay() -> Bool? {
        reads += 1
        return drawn
    }

    func isBarDrawnOnJudgedDisplay() -> Bool? {
        reads += 1
        return drawn
    }

    func isFullScreenSpaceOnJudgedDisplay() -> Bool { fullScreen }
    func isPointerInTopBand() -> Bool { pointerInTopBand }

    func nextWait() {
        if !drawnAfterWaits.isEmpty { drawn = drawnAfterWaits.removeFirst() }
    }
}

@MainActor
private final class FakeOverlay: SpotlightOutlining {
    private(set) var shown: [CGRect] = []
    private(set) var hides = 0
    var isUp: Bool { lastWasShow }
    private var lastWasShow = false

    func show(frame: CGRect) {
        shown.append(frame)
        lastWasShow = true
    }

    func hide() {
        hides += 1
        lastWasShow = false
    }
}

@MainActor
private func controller(
    store: FakeAutohideStore = FakeAutohideStore(),
    pointer: FakePointer = FakePointer(),
    visibility: FakeVisibility = FakeVisibility()
) -> PresentationController {
    PresentationController(store: store, pointer: pointer, visibility: visibility, overlay: FakeOverlay(), pause: { _ in visibility.nextWait() })
}

@MainActor
@Suite("The system menu bar's presentation is the global auto-hide setting, and a reveal at the top edge")
struct PresentationControllerTests {
    @Test("Hiding writes the desktop setting and returns once the bar follows")
    func hideAndShow() async {
        let store = FakeAutohideStore()
        let visibility = FakeVisibility()
        let presentation = controller(store: store, visibility: visibility)
        #expect(presentation.isSupported)
        visibility.drawn = false
        #expect(await presentation.setSystemMenuBarHidden(true))
        visibility.drawn = true
        #expect(await presentation.setSystemMenuBarHidden(false))
        #expect(store.writes == [true, false])
    }

    @Test("A write that doesn't reach the preferences is a failure, with nothing more done")
    func failedWrite() async {
        let store = FakeAutohideStore()
        store.writeReachesPreferences = false
        let visibility = FakeVisibility()
        #expect(await controller(store: store, visibility: visibility).setSystemMenuBarHidden(true) == false)
        #expect(store.notifications == 0)
        #expect(visibility.reads == 0)
    }

    @Test("A bar that doesn't follow is told once more after two seconds, and reported failed if it still doesn't")
    func barDoesNotFollow() async {
        let store = FakeAutohideStore()
        let visibility = FakeVisibility()
        // Asked to hide, but still drawn after both waits: the spike's failure, which a read-back can't see.
        visibility.drawn = true
        visibility.drawnAfterWaits = [true, true]
        #expect(await controller(store: store, visibility: visibility).setSystemMenuBarHidden(true) == false)
        #expect(store.notifications == 2, "the write's own, and one more")
        // The second try works.
        let late = FakeVisibility()
        late.drawn = true
        late.drawnAfterWaits = [true, false]
        let store2 = FakeAutohideStore()
        #expect(await controller(store: store2, visibility: late).setSystemMenuBarHidden(true))
        #expect(store2.notifications == 2)
        // It follows within the first wait: no second notification.
        let quick = FakeVisibility()
        quick.drawn = true
        quick.drawnAfterWaits = [false]
        let store3 = FakeAutohideStore()
        #expect(await controller(store: store3, visibility: quick).setSystemMenuBarHidden(true))
        #expect(store3.notifications == 1)
    }

    @Test("A full-screen Space, or a bar that can't be read, is never called a failure")
    func fullScreenIsNotJudged() async {
        let visibility = FakeVisibility()
        visibility.fullScreen = true
        visibility.drawn = false
        #expect(await controller(visibility: visibility).setSystemMenuBarHidden(false))
        let unknown = FakeVisibility()
        unknown.drawn = nil
        #expect(await controller(visibility: unknown).setSystemMenuBarHidden(true))
    }

    @Test("Nothing macOS can't scope or switch off on its own claims to work")
    func unsupportedRequests() async {
        let store = FakeAutohideStore()
        let presentation = controller(store: store)
        #expect(PresentationController.supportsPerSpace == false)
        #expect(MenuBarPresentationProvider.supportsPerSpaceControl == false)
        #expect(await presentation.setSystemMenuBarHidden(true, spaceID: 3) == false)
        #expect(await presentation.setSystemMenuBarAutoShowDisabled(true, spaceID: 3) == false)
        #expect(await presentation.setSystemMenuBarAutohideHeight(8, spaceID: 3) == false)
        #expect(await presentation.clearSystemMenuBarOverrides(forSpace: 3) == false)
        #expect(await presentation.setSystemMenuBarAutoShowEnabled(false) == false)
        #expect(await presentation.setFullScreenAppearanceOnUserSpace(true) == false)
        #expect(store.writes.isEmpty)
    }

    @Test("A reveal warps once, moves the pointer up to the top edge and leaves it there")
    func reveal() async {
        let pointer = FakePointer()
        let visibility = FakeVisibility()
        visibility.drawn = false
        let path = RevealGesture.path(from: CGPoint(x: 800, y: 300), in: CGRect(x: 0, y: 0, width: 1728, height: 1117))
        pointer.onMove = { count in if count == path.count { visibility.drawn = true } }
        #expect(await controller(pointer: pointer, visibility: visibility).revealSystemMenuBar())
        #expect(pointer.warps == [path[0]], "one warp, not one for each step")
        #expect(pointer.moves == path)
        #expect(pointer.moves.last?.y == 0)
    }

    @Test("When the bar is already shown a reveal moves nothing and reports that it is shown")
    func alreadyShown() async {
        let pointer = FakePointer()
        let visibility = FakeVisibility()
        visibility.drawn = true
        #expect(await controller(pointer: pointer, visibility: visibility).revealSystemMenuBar())
        #expect(pointer.eventCount == 0, "no pointer events at all with the bar shown")
    }

    /// The full-screen finding: there the bar's window stays at the top, so the reveal took the bar for shown and did nothing.
    @Test("In a full-screen Space a reveal runs its pointer path, and the bar counts as down once the pointer is at the top")
    func revealInFullScreen() async {
        let pointer = FakePointer()
        let visibility = FakeVisibility()
        let display = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        // The window server says drawn throughout; FullScreenSpaceSignal turns that into not drawn until the top band.
        visibility.drawn = FullScreenSpaceSignal.drawn(windowServer: true, fullScreenHidesBar: true)
        pointer.onMove = { _ in
            let inTopBand = (pointer.moves.last?.y ?? display.maxY) - display.minY <= 33
            visibility.drawn = FullScreenSpaceSignal.drawn(windowServer: true, fullScreenHidesBar: !inTopBand)
        }
        #expect(await controller(pointer: pointer, visibility: visibility).revealSystemMenuBar())
        #expect(pointer.warps.count == 1)
        #expect(!pointer.moves.isEmpty, "the existing path, no other event")
        #expect(pointer.moves == Array(RevealGesture.path(from: CGPoint(x: 800, y: 300), in: display).prefix(pointer.moves.count)))
    }

    @Test("A reveal stops as soon as the bar is down")
    func stopsWhenShown() async {
        let pointer = FakePointer()
        let visibility = FakeVisibility()
        visibility.drawn = false
        pointer.onMove = { count in if count == 6 { visibility.drawn = true } }
        #expect(await controller(pointer: pointer, visibility: visibility).revealSystemMenuBar())
        let path = RevealGesture.path(from: CGPoint(x: 800, y: 300), in: CGRect(x: 0, y: 0, width: 1728, height: 1117))
        #expect(pointer.moves.count < path.count)
        #expect(pointer.moves.count <= 9, "checked every few steps, so it stops a few steps after the bar came down")
    }

    @Test("Without permission to post events, or without a pointer, a reveal posts nothing and says so")
    func revealRefused() async {
        let denied = FakePointer()
        denied.canPost = false
        #expect(await controller(pointer: denied).revealSystemMenuBar() == false)
        #expect(denied.eventCount == 0)
        let lost = FakePointer()
        lost.start = nil
        #expect(await controller(pointer: lost).revealSystemMenuBar() == false)
        #expect(lost.eventCount == 0)
    }

    @Test("A reveal that doesn't bring the bar down says so")
    func revealThatFails() async {
        let pointer = FakePointer()
        let visibility = FakeVisibility()
        visibility.drawn = false
        #expect(await controller(pointer: pointer, visibility: visibility).revealSystemMenuBar() == false)
        #expect(!pointer.moves.isEmpty)
    }

    @Test("A display with no bar of its own, or a bar that can't be read, gets no pointer events and no failure")
    func noBarToJudge() async {
        let pointer = FakePointer()
        let visibility = FakeVisibility()
        visibility.drawn = nil
        let store = FakeAutohideStore()
        let presentation = controller(store: store, pointer: pointer, visibility: visibility)
        #expect(await presentation.revealSystemMenuBar() == false, "nothing is known to be hidden, so nothing is moved")
        #expect(pointer.eventCount == 0)
        // Choosing Never from such a display isn't a failure, and the system isn't told twice.
        #expect(await presentation.setSystemMenuBarHidden(false))
        #expect(await presentation.setSystemMenuBarHidden(true))
        #expect(store.notifications == 2)
    }

    @Test("A hide with the pointer in the top band isn't judged, and a show or a hide with it away is")
    func topBandIsNotJudged() async {
        let visibility = FakeVisibility()
        visibility.drawn = true
        visibility.pointerInTopBand = true
        let store = FakeAutohideStore()
        #expect(await controller(store: store, visibility: visibility).setSystemMenuBarHidden(true))
        #expect(store.notifications == 1, "no second try: the pointer revealed the bar, nothing failed")
        visibility.pointerInTopBand = false
        visibility.drawnAfterWaits = [true, true]
        #expect(await controller(store: FakeAutohideStore(), visibility: visibility).setSystemMenuBarHidden(true) == false)
    }

    private final class Box {
        var presentation: PresentationController?
    }

    @Test("A newer choice supersedes an older one's check, which then reports nothing")
    func superseded() async {
        let store = FakeAutohideStore()
        let visibility = FakeVisibility()
        visibility.drawn = true
        let box = Box()
        var first = true
        let presentation = PresentationController(
            store: store, pointer: FakePointer(), visibility: visibility, overlay: FakeOverlay(),
            pause: { _ in
                // While the first choice waits for the bar, the person chooses the opposite.
                guard first else { return }
                first = false
                _ = await box.presentation?.setSystemMenuBarHidden(false)
            }
        )
        box.presentation = presentation
        #expect(await presentation.setSystemMenuBarHidden(true), "the superseded choice is not a failure")
        #expect(store.writes == [true, false])
        #expect(store.notifications == 2, "the first choice told the system once, the second once, and no retry")
    }

    @Test("A change made in System Settings during the wait also ends the check")
    func changedElsewhere() async {
        let store = FakeAutohideStore()
        let visibility = FakeVisibility()
        visibility.drawn = true
        let presentation = PresentationController(
            store: store, pointer: FakePointer(), visibility: visibility, overlay: FakeOverlay(), pause: { _ in store.stored = false }
        )
        #expect(await presentation.setSystemMenuBarHidden(true))
        #expect(store.notifications == 1)
    }

    @Test("A hide isn't judged while a menu bar menu is open, and is once it closes")
    func menuOpenIsNotJudged() async {
        let visibility = FakeVisibility()
        visibility.drawn = true
        let store = FakeAutohideStore()
        let presentation = controller(store: store, visibility: visibility)
        presentation.isMenuOpen = { true }
        #expect(await presentation.setSystemMenuBarHidden(true))
        #expect(store.notifications == 1, "no second try: the menu keeps the bar down")
        presentation.isMenuOpen = { false }
        visibility.drawnAfterWaits = [true, true]
        #expect(await presentation.setSystemMenuBarHidden(true) == false)
    }

    @Test("A second press replaces the first: the first is cancelled and reports false, and only one reveal runs")
    func secondPressCancelsFirst() async {
        let pointer = FakePointer()
        let visibility = FakeVisibility()
        visibility.drawn = false
        // Only the second press should get as far as the pause. The bar comes down there, once the first press has ended.
        // Two presses getting there open the gate as well, so a first press that wasn't cancelled fails instead of hanging.
        let barMayDrop = Gate()
        var pauses = 0
        let presentation = PresentationController(
            store: FakeAutohideStore(), pointer: pointer, visibility: visibility, overlay: FakeOverlay(),
            pause: { _ in
                pauses += 1
                if pauses > 1 { barMayDrop.open() }
                await barMayDrop.wait()
                visibility.drawn = true
            }
        )
        // Pressed from inside the first press's opening move, so the first is always under way by then.
        var second: Task<Bool, Never>?
        pointer.onMove = { _ in
            guard second == nil else { return }
            second = Task {
                defer { barMayDrop.open() }
                return await presentation.revealSystemMenuBar()
            }
        }
        let first = await presentation.revealSystemMenuBar()
        barMayDrop.open()
        #expect(first == false)
        #expect(await second?.value == true)
        #expect(pointer.warps.count == 2)
    }
}

/// Holds an async read until the test opens it.
@MainActor
private final class Gate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var isOpen = false

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func waitUntilWaiting() async {
        for _ in 0 ..< 400 where continuation == nil { try? await Task.sleep(for: .milliseconds(5)) }
    }

    func open() {
        isOpen = true
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
@Suite("The spotlight outlines the item it is asked for, only while that item is drawn")
struct SpotlightControllerTests {
    private final class Items {
        var drawn: [(identifier: String, frame: CGRect)]

        init(_ drawn: [(identifier: String, frame: CGRect)]) {
            self.drawn = drawn
        }
    }

    private func spotlight(_ items: Items, overlay: FakeOverlay = FakeOverlay()) -> PresentationController {
        let presentation = PresentationController(
            store: FakeAutohideStore(), pointer: FakePointer(), visibility: FakeVisibility(), overlay: overlay,
            spotlightInterval: .seconds(3600), pause: { _ in }
        )
        presentation.drawnItems = { items.drawn }
        presentation.menuBarBands = { [CGRect(x: 0, y: 0, width: 1728, height: 37)] }
        return presentation
    }

    @Test("An item that isn't drawn now is refused, and an item that is gets an outline that only it can put out")
    func landsAndReleases() async {
        let overlay = FakeOverlay()
        let presentation = spotlight(Items([("com.a.app:Item-0", CGRect(x: 1000, y: 6, width: 30, height: 24))]), overlay: overlay)
        #expect(await presentation.setItemSpotlighted(true, forItemIdentifier: "com.hidden.app:Item-0") == false)
        #expect(overlay.shown.isEmpty, "a concealed item with a remembered frame isn't outlined")
        #expect(await presentation.setItemSpotlighted(true, forItemIdentifier: "com.a.app:Item-0"))
        #expect(overlay.isUp)
        // A late release from another tile doesn't put out this item's outline.
        #expect(await presentation.setItemSpotlighted(false, forItemIdentifier: "com.b.app:Item-0"))
        #expect(overlay.isUp)
        #expect(await presentation.setItemSpotlighted(false, forItemIdentifier: "com.a.app:Item-0"))
        #expect(!overlay.isUp)
    }

    @Test("Two items with the same title are outlined at their own frames")
    func sameTitle() async {
        let overlay = FakeOverlay()
        let one = CGRect(x: 900, y: 6, width: 30, height: 24)
        let two = CGRect(x: 1200, y: 6, width: 30, height: 24)
        let presentation = spotlight(Items([("a:Item-0", one), ("b:Item-0", two)]), overlay: overlay)
        _ = await presentation.setItemSpotlighted(true, forItemIdentifier: "b:Item-0")
        #expect(overlay.shown.last?.midX == two.midX)
        _ = await presentation.setItemSpotlighted(true, forItemIdentifier: "a:Item-0")
        #expect(overlay.shown.last?.midX == one.midX)
    }

    @Test("A stranded frame is refused, and so is one that is off every bar")
    func offBar() async {
        let presentation = spotlight(Items([
            ("stranded", CGRect(x: -1, y: 6, width: 30, height: 24)),
            ("offend", CGRect(x: 1800, y: 6, width: 30, height: 24)),
            ("fine", CGRect(x: 900, y: 6, width: 30, height: 24)),
        ]))
        #expect(await presentation.setItemSpotlighted(true, forItemIdentifier: "stranded") == false)
        #expect(await presentation.setItemSpotlighted(true, forItemIdentifier: "offend") == false)
        #expect(await presentation.setItemSpotlighted(true, forItemIdentifier: "fine"))
    }

    @Test("When the outlined item moves, the outline follows; when it vanishes or leaves the bar, the outline goes")
    func followsTheItem() async {
        let overlay = FakeOverlay()
        let items = Items([("a", CGRect(x: 900, y: 6, width: 30, height: 24))])
        let presentation = spotlight(items, overlay: overlay)
        _ = await presentation.setItemSpotlighted(true, forItemIdentifier: "a")
        items.drawn = [("a", CGRect(x: 1000, y: 6, width: 30, height: 24))]
        await presentation.refreshSpotlight()
        #expect(overlay.shown.last?.midX == 1015)
        #expect(overlay.isUp)
        items.drawn = [("a", CGRect(x: -1, y: 6, width: 30, height: 24))]
        await presentation.refreshSpotlight()
        #expect(!overlay.isUp, "pushed off the bar")
        _ = await presentation.setItemSpotlighted(true, forItemIdentifier: "a")
        #expect(!overlay.isUp, "a stranded item still can't be lit")
        items.drawn = [("a", CGRect(x: 800, y: 6, width: 30, height: 24))]
        _ = await presentation.setItemSpotlighted(true, forItemIdentifier: "a")
        items.drawn = []
        await presentation.refreshSpotlight()
        #expect(!overlay.isUp, "the item quit")
    }

    @Test("A lit outline is judged again on its own: it goes when the bar stops showing the item, and nothing runs before one is lit")
    func ticksWhileLit() async {
        let overlay = FakeOverlay()
        let items = Items([("a", CGRect(x: 900, y: 6, width: 30, height: 24))])
        var reads = 0
        let presentation = PresentationController(
            store: FakeAutohideStore(), pointer: FakePointer(), visibility: FakeVisibility(), overlay: overlay,
            spotlightInterval: .milliseconds(5), pause: { _ in }
        )
        presentation.drawnItems = {
            reads += 1
            return items.drawn
        }
        presentation.menuBarBands = { [CGRect(x: 0, y: 0, width: 1728, height: 37)] }
        try? await Task.sleep(for: .milliseconds(40))
        #expect(reads == 0, "idle cost is zero while nothing is lit")
        _ = await presentation.setItemSpotlighted(true, forItemIdentifier: "a")
        #expect(overlay.isUp)
        items.drawn = [("a", CGRect(x: 1000, y: 6, width: 30, height: 24))]
        for _ in 0 ..< 200 where overlay.shown.last?.midX != 1015 { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(overlay.shown.last?.midX == 1015, "it follows the item without being told")
        // The bar no longer lists it (overflowed, concealed, bar slid away).
        items.drawn = []
        for _ in 0 ..< 200 where overlay.isUp { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(!overlay.isUp)
        let readsAfter = reads
        try? await Task.sleep(for: .milliseconds(40))
        #expect(reads == readsAfter, "and it stops reading once the outline is gone")
    }

    @Test("A read without the item puts the outline out at once; a missing read is let go once, and clears it the second time")
    func verdicts() async {
        let overlay = FakeOverlay()
        let items = Items([("a", CGRect(x: 900, y: 6, width: 30, height: 24))])
        let noRead = FixtureState(false)
        let presentation = PresentationController(
            store: FakeAutohideStore(), pointer: FakePointer(), visibility: FakeVisibility(), overlay: overlay,
            spotlightInterval: .seconds(3600), pause: { _ in }
        )
        presentation.drawnItems = { noRead.value ? nil : items.drawn }
        presentation.menuBarBands = { [CGRect(x: 0, y: 0, width: 1728, height: 37)] }
        _ = await presentation.setItemSpotlighted(true, forItemIdentifier: "a")
        #expect(overlay.isUp)
        // No bar read: once is let go.
        noRead.value = true
        await presentation.refreshSpotlight()
        #expect(overlay.isUp, "one missed read doesn't put the outline out")
        await presentation.refreshSpotlight()
        #expect(!overlay.isUp, "a second one does")
        // A read that doesn't have the item clears at once.
        noRead.value = false
        _ = await presentation.setItemSpotlighted(true, forItemIdentifier: "a")
        items.drawn = [("b", CGRect(x: 1000, y: 6, width: 30, height: 24))]
        await presentation.refreshSpotlight()
        #expect(!overlay.isUp, "the bar says the item isn't on it")
        // A miss between two good reads starts the count again.
        items.drawn = [("a", CGRect(x: 900, y: 6, width: 30, height: 24))]
        _ = await presentation.setItemSpotlighted(true, forItemIdentifier: "a")
        noRead.value = true
        await presentation.refreshSpotlight()
        noRead.value = false
        await presentation.refreshSpotlight()
        noRead.value = true
        await presentation.refreshSpotlight()
        #expect(overlay.isUp)
        // Lighting with no bar read refuses.
        presentation.clearSpotlight()
        #expect(await presentation.setItemSpotlighted(true, forItemIdentifier: "a") == false)
    }

    @Test("Lighting an item that is already lit returns at once and reads nothing, so a missed read can't leave the outline stuck")
    func relightIsAReturn() async {
        let overlay = FakeOverlay()
        var reads = 0
        let noRead = FixtureState(false)
        let presentation = PresentationController(
            store: FakeAutohideStore(), pointer: FakePointer(), visibility: FakeVisibility(), overlay: overlay,
            spotlightInterval: .seconds(3600), pause: { _ in }
        )
        presentation.drawnItems = {
            reads += 1
            return noRead.value ? nil : [("a", CGRect(x: 900, y: 6, width: 30, height: 24))]
        }
        presentation.menuBarBands = { [CGRect(x: 0, y: 0, width: 1728, height: 37)] }
        #expect(await presentation.setItemSpotlighted(true, forItemIdentifier: "a"))
        let before = reads
        noRead.value = true
        #expect(await presentation.setItemSpotlighted(true, forItemIdentifier: "a"), "already lit")
        #expect(reads == before, "no read for it")
        #expect(overlay.isUp)
        // The re-check judges it, and puts it out after a second miss.
        await presentation.refreshSpotlight()
        await presentation.refreshSpotlight()
        #expect(!overlay.isUp)
    }

    @Test("Lighting the lit item again overtakes another item's light that is in flight, which then shows nothing")
    func relightOvertakesALightInFlight() async {
        let overlay = FakeOverlay()
        let presentation = PresentationController(
            store: FakeAutohideStore(), pointer: FakePointer(), visibility: FakeVisibility(), overlay: overlay,
            spotlightInterval: .seconds(3600), pause: { _ in }
        )
        let gate = Gate()
        var holdNext = false
        presentation.drawnItems = {
            if holdNext {
                holdNext = false
                await gate.wait()
            }
            return [("a", CGRect(x: 900, y: 6, width: 30, height: 24)), ("b", CGRect(x: 1200, y: 6, width: 30, height: 24))]
        }
        presentation.menuBarBands = { [CGRect(x: 0, y: 0, width: 1728, height: 37)] }
        #expect(await presentation.setItemSpotlighted(true, forItemIdentifier: "a"))
        holdNext = true
        async let lightB = presentation.setItemSpotlighted(true, forItemIdentifier: "b")
        await gate.waitUntilWaiting()
        // The pointer comes back to the lit item while B's read is in flight.
        #expect(await presentation.setItemSpotlighted(true, forItemIdentifier: "a"))
        gate.open()
        #expect(await lightB == false, "overtaken")
        #expect(overlay.isUp)
        #expect(!overlay.shown.contains { $0.midX == 1215 }, "B was never shown")
        #expect(overlay.shown.last?.midX == 915)
    }

    @Test("Two judgements finishing out of order: only the newest is applied")
    func outOfOrder() async {
        let overlay = FakeOverlay()
        let presentation = PresentationController(
            store: FakeAutohideStore(), pointer: FakePointer(), visibility: FakeVisibility(), overlay: overlay,
            spotlightInterval: .seconds(3600), pause: { _ in }
        )
        let first = Gate()
        let second = Gate()
        var reads = 0
        presentation.drawnItems = {
            reads += 1
            let mine = reads
            switch mine {
            case 1: return [("a", CGRect(x: 900, y: 6, width: 30, height: 24))]
            case 2:
                await first.wait()
                // The older judgement: the item is at an old seat.
                return [("a", CGRect(x: 700, y: 6, width: 30, height: 24))]
            default:
                await second.wait()
                return [("a", CGRect(x: 1100, y: 6, width: 30, height: 24))]
            }
        }
        presentation.menuBarBands = { [CGRect(x: 0, y: 0, width: 1728, height: 37)] }
        _ = await presentation.setItemSpotlighted(true, forItemIdentifier: "a")
        async let older: Void = presentation.refreshSpotlight()
        await first.waitUntilWaiting()
        async let newer: Void = presentation.refreshSpotlight()
        await second.waitUntilWaiting()
        // The newer one finishes first, then the older one, which must not move the outline back.
        second.open()
        await newer
        first.open()
        await older
        #expect(overlay.shown.last?.midX == 1115, "the newest judgement's frame stands")
        #expect(!overlay.shown.contains { $0.midX == 715 })
    }

    @Test("A light that was overtaken while the bar was read shows nothing")
    func overtaken() async {
        let overlay = FakeOverlay()
        let presentation = PresentationController(
            store: FakeAutohideStore(), pointer: FakePointer(), visibility: FakeVisibility(), overlay: overlay,
            spotlightInterval: .seconds(3600), pause: { _ in }
        )
        let gate = Gate()
        presentation.drawnItems = {
            await gate.wait()
            return [("a", CGRect(x: 900, y: 6, width: 30, height: 24))]
        }
        presentation.menuBarBands = { [CGRect(x: 0, y: 0, width: 1728, height: 37)] }
        async let light = presentation.setItemSpotlighted(true, forItemIdentifier: "a")
        await gate.waitUntilWaiting()
        // The pointer left the tile while the bar was being read.
        _ = await presentation.setItemSpotlighted(false, forItemIdentifier: "a")
        gate.open()
        #expect(await light == false)
        #expect(!overlay.isUp)
        #expect(overlay.shown.isEmpty)
    }

    @Test("Clearing puts out the outline whoever lit it")
    func clears() async {
        let overlay = FakeOverlay()
        let presentation = spotlight(Items([("a", CGRect(x: 900, y: 6, width: 30, height: 24))]), overlay: overlay)
        _ = await presentation.setItemSpotlighted(true, forItemIdentifier: "a")
        presentation.clearSpotlight()
        #expect(!overlay.isUp)
        await presentation.refreshSpotlight()
        #expect(!overlay.isUp, "nothing is refreshed once cleared")
    }
}

@MainActor
private final class RecordingSpotlight: MenuBarItemSpotlighting {
    var isSupported = true
    var landing = true
    private(set) var calls: [String] = []
    /// While set, an answer waits, so a test can close the panel in the middle of one.
    var gate: CheckedContinuation<Void, Never>?
    var holdsNextAnswer = false

    func setItemSpotlighted(_ spotlighted: Bool, forItemIdentifier identifier: String) async -> Bool {
        calls.append("\(spotlighted ? "on" : "off") \(identifier)")
        if spotlighted, holdsNextAnswer {
            holdsNextAnswer = false
            await withCheckedContinuation { gate = $0 }
        }
        return spotlighted ? landing : true
    }

    func clearSpotlight() { calls.append("clear") }

    func release() {
        gate?.resume()
        gate = nil
    }
}

@MainActor
@Suite("A Layout tile pairs every outline with its release, wherever the tile goes")
struct ItemSpotlightTrackerTests {
    private func wait(_ condition: () -> Bool) async {
        for _ in 0 ..< 200 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test("Hovering lights the item, and ending puts out the identity that was lit")
    func hoverAndEnd() async {
        let spotlight = RecordingSpotlight()
        let tracker = ItemSpotlightTracker { spotlight }
        tracker.begin(identifier: "a:Item-0", delay: .zero)
        await wait { tracker.isLit }
        #expect(spotlight.calls == ["on a:Item-0"])
        tracker.end()
        await wait { spotlight.calls.count == 2 }
        #expect(spotlight.calls == ["on a:Item-0", "off a:Item-0"])
        #expect(!tracker.isLit)
    }

    @Test("A tile recycled for another item still puts out the outline it put up, under the old identity")
    func recycled() async {
        let spotlight = RecordingSpotlight()
        let tracker = ItemSpotlightTracker { spotlight }
        tracker.begin(identifier: "old:Item-0", delay: .zero)
        await wait { tracker.isLit }
        // The tile adopts another item and ends the spotlight first, as `adopt(item:)` does.
        tracker.end()
        tracker.begin(identifier: "new:Item-0", delay: .zero)
        await wait { tracker.isLit }
        #expect(spotlight.calls.contains("off old:Item-0"))
        #expect(tracker.litIdentifier == "new:Item-0")
    }

    @Test("A tile removed from its window while the answer is pending leaves nothing outlined")
    func removedWhileLighting() async {
        let spotlight = RecordingSpotlight()
        spotlight.holdsNextAnswer = true
        let tracker = ItemSpotlightTracker { spotlight }
        tracker.begin(identifier: "a:Item-0", delay: .zero)
        await wait { spotlight.gate != nil }
        tracker.end()
        spotlight.release()
        await wait { spotlight.calls.contains("off a:Item-0") }
        #expect(spotlight.calls == ["on a:Item-0", "off a:Item-0"])
        #expect(!tracker.isLit)
    }

    @Test("An item that isn't drawn is refused and the tile is not left lit")
    func refused() async {
        let spotlight = RecordingSpotlight()
        spotlight.landing = false
        let tracker = ItemSpotlightTracker { spotlight }
        tracker.begin(identifier: "hidden:Item-0", delay: .zero)
        await wait { !spotlight.calls.isEmpty }
        try? await Task.sleep(for: .milliseconds(20))
        #expect(!tracker.isLit)
        tracker.end()
        try? await Task.sleep(for: .milliseconds(20))
        #expect(spotlight.calls == ["on hidden:Item-0"], "nothing to put out")
    }

    @Test("An outline ends when the app hides, and when the tile's window is miniaturised")
    func endsOnHideAndMiniaturise() async {
        let spotlight = RecordingSpotlight()
        let center = NotificationCenter()
        let tracker = ItemSpotlightTracker(notifications: center) { spotlight }
        tracker.begin(identifier: "a:Item-0", delay: .zero)
        await wait { tracker.isLit }
        await wait { tracker.isWatchingLifecycle }
        try? await Task.sleep(for: .milliseconds(20))
        center.post(name: NSApplication.didHideNotification, object: nil)
        await wait { !tracker.isLit }
        #expect(!tracker.isLit)
        await wait { spotlight.calls.contains("off a:Item-0") }
        #expect(spotlight.calls == ["on a:Item-0", "off a:Item-0"])
    }

    @Test("A tile's window going into the Dock ends its outline")
    func endsOnMiniaturise() async {
        let spotlight = RecordingSpotlight()
        let center = NotificationCenter()
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let tracker = ItemSpotlightTracker(notifications: center) { spotlight }
        tracker.begin(identifier: "a:Item-0", window: window, delay: .zero)
        await wait { tracker.isLit }
        try? await Task.sleep(for: .milliseconds(20))
        center.post(name: NSWindow.willMiniaturizeNotification, object: NSWindow())
        try? await Task.sleep(for: .milliseconds(20))
        #expect(tracker.isLit, "another window's miniaturising isn't this tile's")
        center.post(name: NSWindow.willMiniaturizeNotification, object: window)
        await wait { !tracker.isLit }
        #expect(!tracker.isLit)
    }

    @Test("A control item has no identity to light")
    func controlItem() async {
        let spotlight = RecordingSpotlight()
        let tracker = ItemSpotlightTracker { spotlight }
        tracker.begin(identifier: nil, delay: .zero)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(spotlight.calls.isEmpty)
    }
}

@MainActor
@Suite("Search outlines the highlighted item only while it is presented")
struct SearchSpotlightTests {
    @Test("A highlight that moves on within the settle delay asks for no outline of the rows it left, and one that stays asks once")
    func settleDelay() async {
        let spotlight = RecordingSpotlight()
        let follower = SearchSpotlight(settleDelay: .milliseconds(300)) { spotlight }
        follower.present(identifier: "a:Item-0")
        // The first row's task starts and waits out its delay; the highlight moves on before that is over (the moves are at about 40 and 80 ms, the check at about 120 ms, of the 300).
        try? await Task.sleep(for: .milliseconds(40))
        follower.select(identifier: "b:Item-0")
        try? await Task.sleep(for: .milliseconds(40))
        follower.select(identifier: "c:Item-0")
        try? await Task.sleep(for: .milliseconds(40))
        #expect(spotlight.calls.isEmpty, "nothing is asked for while the highlight is still moving")
        await wait { follower.lit == "c:Item-0" }
        #expect(spotlight.calls == ["on c:Item-0"], "only the row it settled on")
    }

    private func wait(_ condition: () -> Bool) async {
        for _ in 0 ..< 200 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test("Open, select, close, reopen: the first row is outlined again, and nothing stays after close")
    func reopen() async {
        let spotlight = RecordingSpotlight()
        let follower = SearchSpotlight(settleDelay: .zero) { spotlight }
        follower.present(identifier: "a:Item-0")
        await wait { follower.lit == "a:Item-0" }
        #expect(spotlight.calls == ["on a:Item-0"])
        follower.dismiss()
        #expect(follower.lit == nil)
        #expect(spotlight.calls.last == "clear")
        // Reopened on the same row, whose selection didn't change: it is outlined again.
        follower.present(identifier: "a:Item-0")
        await wait { follower.lit == "a:Item-0" }
        #expect(spotlight.calls.filter { $0 == "on a:Item-0" }.count == 2)
    }

    @Test("Moving the highlight moves the outline, and a row that isn't an item has none")
    func moving() async {
        let spotlight = RecordingSpotlight()
        let follower = SearchSpotlight(settleDelay: .zero) { spotlight }
        follower.present(identifier: "a:Item-0")
        await wait { follower.lit == "a:Item-0" }
        follower.select(identifier: "b:Item-0")
        await wait { follower.lit == "b:Item-0" }
        #expect(spotlight.calls == ["on a:Item-0", "off a:Item-0", "on b:Item-0"])
        follower.select(identifier: nil)
        await wait { follower.lit == nil }
        #expect(spotlight.calls.last == "off b:Item-0")
    }

    @Test("A selection followed at once by a close leaves no outline, even when the answer arrives late")
    func closeDuringAnswer() async {
        let spotlight = RecordingSpotlight()
        spotlight.holdsNextAnswer = true
        let follower = SearchSpotlight(settleDelay: .zero) { spotlight }
        follower.present(identifier: "a:Item-0")
        await wait { spotlight.gate != nil }
        follower.dismiss()
        spotlight.release()
        await wait { spotlight.calls.contains("off a:Item-0") }
        #expect(follower.lit == nil)
        #expect(spotlight.calls.contains("clear"))
        #expect(spotlight.calls.last == "off a:Item-0", "the late outline is put out again")
    }

    @Test("Dismissing a Search that was never presented leaves another surface's outline alone")
    func dismissWhenNotPresented() async {
        let spotlight = RecordingSpotlight()
        let follower = SearchSpotlight(settleDelay: .zero) { spotlight }
        follower.dismiss()
        #expect(spotlight.calls.isEmpty, "no clear: a Layout tile's outline isn't Search's to put out")
    }

    @Test("A change while closed lights nothing")
    func closedChangesAreQuiet() async {
        let spotlight = RecordingSpotlight()
        let follower = SearchSpotlight(settleDelay: .zero) { spotlight }
        follower.select(identifier: "a:Item-0")
        try? await Task.sleep(for: .milliseconds(20))
        #expect(spotlight.calls.isEmpty)
    }
}
