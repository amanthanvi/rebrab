//
//  ZenRevealGestureTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// MB-REV-016: during Zen Mode nothing reveals unless the person asks at the Mac through Rebrab's own UI or a hotkey.
/// A gesture reveals nothing, a click still closes, a swap isn't entered, and what Zen's end reveals waits for a drag.
@MainActor
@Suite("Zen Mode: reveal gestures stand down", .serialized, .scratchDefaults)
struct ZenRevealGestureTests {
    /// The sections hold their app state weakly: the test keeps each one alive.
    @MainActor
    final class Keep {
        var states: [AppState] = []
    }

    private let keep = Keep()

    /// An app state whose sections run against a recording controller; hidden names the sections that are hidden.
    private func make(hidden: Set<MenuBarSectionName> = Set(MenuBarSectionName.allCases)) -> (AppState, RecordingSectionController) {
        let appState = AppState()
        keep.states.append(appState)
        let controller = RecordingSectionController()
        controller.hiddenSections = hidden
        appState.menuBarManager.sectionController = controller
        // Setup would give the event manager its app state; a click's reveal reads the sections through it.
        appState.hidEventManager.appState = appState
        for section in appState.menuBarManager.sections {
            section.attachForTesting(appState)
        }
        return (appState, controller)
    }

    /// Runs body with an inline reveal known to fit, and the Rebrab Bar observed rather than drawn.
    private func inline(_ body: () -> Void) {
        let capacity = RevealCapacity(available: 4000, answer: .inactive, nativeOverflow: false)
        MenuBarSection.$capacityForTesting.withValue(capacity) {
            MenuBarSection.$rebrabBarForTesting.withValue({ _ in /* Not drawn. */ }) {
                body()
            }
        }
    }

    private func hidden(_ appState: AppState) throws -> MenuBarSection {
        try #require(appState.menuBarManager.section(withName: .hidden))
    }

    // MARK: G1, show()

    @Test("During Zen a gesture reveals nothing and owns nothing; a request or Rebrab's own reveal still shows")
    func gestureStandsDown() throws {
        for origin in [RevealOrigin.gesture, .request, .automatic] {
            let (appState, controller) = make()
            appState.menuBarManager.toggleZenMode()
            inline { try? hidden(appState).show(origin: origin) }
            if origin == .gesture {
                #expect(controller.shownSections.isEmpty, "a gesture during Zen")
                #expect(appState.menuBarManager.lastUserRevealDate == nil, "a blocked gesture owns nothing")
            } else {
                #expect(controller.shownSections == [.hidden], "\(origin) during Zen")
            }
        }
        let (appState, controller) = make()
        inline { try? hidden(appState).show(origin: .gesture) }
        #expect(controller.shownSections == [.hidden], "a gesture with Zen off")
    }

    @Test("Only a gesture with Zen on stands down")
    func gestureDecision() {
        #expect(MenuBarSection.gestureStandsDown(.gesture, isZenModeActive: true))
        #expect(!MenuBarSection.gestureStandsDown(.gesture, isZenModeActive: false))
        #expect(!MenuBarSection.gestureStandsDown(.request, isZenModeActive: true))
        #expect(!MenuBarSection.gestureStandsDown(.automatic, isZenModeActive: true))
    }

    // MARK: Gestures at Zen's start

    @Test("Zen's start abandons an armed hover show, a remembered first click and the click guard")
    func abandonRevealGestures() {
        let manager = AppState().hidEventManager
        manager.pendingHoverAction = .show
        manager.hoverTask = Task { try await Task.sleep(for: .seconds(60)) }
        manager.pendingMenuBarClick = (ContinuousClock.now, CGMainDisplayID())
        manager.showOnClickGuardRegion = CGRect(x: 0, y: 0, width: 40, height: 24)

        manager.abandonRevealGestures()

        #expect(manager.pendingHoverAction == nil)
        #expect(manager.hoverTask == nil)
        #expect(manager.pendingMenuBarClick == nil)
        #expect(manager.showOnClickGuardRegion == nil, "the guard is disarmed")
    }

    @Test("A press the guard swallowed keeps its mouse-up, and a pending hover hide is left alone")
    func abandonKeepsOwnedMouseUp() {
        let manager = AppState().hidEventManager
        manager.guardMouseUpState = .swallowing
        manager.pendingHoverAction = .hide
        manager.abandonRevealGestures()
        #expect(manager.guardMouseUpState == .swallowingThenDisarm, "the owned mouse-up is still swallowed")
        #expect(manager.pendingHoverAction == .hide)
    }

    // MARK: G2, the click

    @Test("A click reveals only a hidden section, and never during Zen; it still closes one that is out")
    func clickDecision() {
        #expect(HIDEventManager.clickReveals(sectionIsHidden: true, isZenModeActive: false))
        #expect(!HIDEventManager.clickReveals(sectionIsHidden: true, isZenModeActive: true))
        #expect(!HIDEventManager.clickReveals(sectionIsHidden: false, isZenModeActive: false))
        #expect(!HIDEventManager.clickReveals(sectionIsHidden: false, isZenModeActive: true))
    }

    @Test("During Zen a click's reveal is refused before it touches anything; with the section out it still hides")
    func clickRevealSection() throws {
        let (appState, controller) = make()
        appState.menuBarManager.toggleZenMode()
        appState.hidEventManager.isHoverReveal = true
        inline { appState.hidEventManager.revealSection(.hidden) }
        #expect(controller.shownSections.isEmpty)
        #expect(appState.hidEventManager.isHoverReveal, "the refusal comes before the click takes the section over")
        #expect(appState.menuBarManager.lastUserRevealDate == nil)
        appState.menuBarManager.toggleZenMode()
        inline { appState.hidEventManager.revealSection(.hidden) }
        #expect(controller.shownSections == [.hidden], "Zen off")
    }

    @Test("During Zen a click on a section that is out still puts it away")
    func clickHidesDuringZen() {
        let (appState, controller) = make(hidden: [.alwaysHidden])
        appState.menuBarManager.toggleZenMode()
        #expect(controller.hideCount == 1, "Zen's start put Hidden away")
        // The recording controller still says Hidden is out, as a section shown again by the person's own ask would be.
        inline { appState.hidEventManager.revealSection(.hidden) }
        #expect(controller.hideCount == 2, "the click hid it")
        #expect(controller.shownSections.isEmpty)
        appState.menuBarManager.toggleZenMode()
    }

    // MARK: The Rebrab Bar's folder

    @Test("Zen's start closes a folder open in the Rebrab Bar, never a section's presentation, which its hide closes")
    func folderCloses() {
        #expect(MenuBarManager.closesForZen(presentation: .folder, isVisible: true))
        #expect(!MenuBarManager.closesForZen(presentation: .folder, isVisible: false))
        #expect(!MenuBarManager.closesForZen(presentation: .section, isVisible: true))
    }

    // MARK: Zen's end and a drag

    @Test("Zen ending mid-drag reveals nothing until the drag stops, then what was open before Zen, once")
    func endDefersForDrag() throws {
        let (appState, controller) = make(hidden: [.alwaysHidden])
        let manager = appState.menuBarManager
        manager.activateZenMode()
        #expect(manager.sectionsRevealedBeforeZenMode == [.hidden])
        controller.hiddenSections = Set(MenuBarSectionName.allCases)

        manager.deactivateZenMode(dragging: true)
        #expect(!manager.isZenModeActive, "the gestures are allowed again at once")
        #expect(controller.shownSections.isEmpty, "nothing reveals under the drag")
        inline { manager.finishZenRestoreIfPending() }
        #expect(controller.shownSections == [.hidden])
        inline { manager.finishZenRestoreIfPending() }
        #expect(controller.shownSections == [.hidden], "a second drag stop adds nothing")
    }

    @Test("Zen off and on again in one drag: the drag's stop restores nothing, and the next end restores the first set")
    func offAndOnInOneDrag() throws {
        let (appState, controller) = make(hidden: [.alwaysHidden])
        let manager = appState.menuBarManager
        manager.activateZenMode()
        controller.hiddenSections = Set(MenuBarSectionName.allCases)
        manager.deactivateZenMode(dragging: true)
        manager.activateZenMode()
        inline { manager.finishZenRestoreIfPending() }
        #expect(controller.shownSections.isEmpty, "Zen is on again")
        #expect(manager.sectionsRevealedBeforeZenMode == [.hidden], "the first Zen's set is kept")
        inline { manager.deactivateZenMode(dragging: false) }
        #expect(controller.shownSections == [.hidden])
    }

    @Test("Zen starting mid-drag conceals at once; its end reads the live drag flag and waits for the stop")
    func startAndEndMidDrag() {
        let (appState, controller) = make(hidden: [.alwaysHidden])
        let manager = appState.menuBarManager
        // Setup would give the manager its app state; deactivateZenMode() reads the live drag flag through it.
        manager.appState = appState
        #expect(manager.appState === appState)
        appState.hidEventManager.isDraggingMenuBarItem = true
        manager.activateZenMode()
        #expect(controller.hideCount == 1, "the open section is put away at once, drag or not")
        controller.hiddenSections = Set(MenuBarSectionName.allCases)
        manager.deactivateZenMode()
        #expect(manager.zenRestoreWaitsForDrag, "the live flag says a drag is under way")
        #expect(controller.shownSections.isEmpty)
        appState.hidEventManager.isDraggingMenuBarItem = false
        inline { manager.finishZenRestoreIfPending() }
        #expect(controller.shownSections == [.hidden])
    }

    @Test("The drag's stop records whether Always Hidden was out before anything it runs can change it")
    func dropVisibilityRecordedAtStop() {
        let (appState, controller) = make()
        // Setup would give the item manager its app state.
        appState.itemManager.appState = appState
        controller.revealedSection = .alwaysHidden
        appState.itemManager.noteDragStopped()
        controller.revealedSection = nil
        #expect(appState.itemManager.dragMembership.alwaysHiddenShownAtDrop == true)
        #expect(MenuBarItemManager.dropVisibility(recorded: true, live: false))
        #expect(!MenuBarItemManager.dropVisibility(recorded: false, live: true))
        #expect(MenuBarItemManager.dropVisibility(recorded: nil, live: true), "no stop recorded: as it is now")
        #expect(!MenuBarItemManager.dropVisibility(recorded: nil, live: false))
    }

    @Test("Zen ending with no drag restores at once")
    func endWithoutDrag() throws {
        let (appState, controller) = make(hidden: [.alwaysHidden])
        let manager = appState.menuBarManager
        manager.activateZenMode()
        controller.hiddenSections = Set(MenuBarSectionName.allCases)
        inline { manager.deactivateZenMode(dragging: false) }
        #expect(controller.shownSections == [.hidden])
    }

    /// Closure item 13: Zen's hide ended the grant, and its end is Rebrab's own reveal, which never asks.
    @Test("A locked section unlocked and open before Zen loses its grant to Zen's hide, doesn't come back at its end, and nothing asks again")
    func lockedSectionStaysShut() async throws {
        let (appState, controller) = make(hidden: [.alwaysHidden])
        let manager = appState.menuBarManager
        let script = RevealLockScript()
        let defaults = try RevealLockFixture.defaults()
        manager.revealGate = RevealLockFixture.gate(script, RevealLockClock(), defaults)
        #expect(await manager.revealGate.unlock([.hidden]), "the person unlocks Hidden before Zen")
        #expect(!manager.revealGate.isLocked(.hidden))
        #expect(script.asked == 1)

        manager.activateZenMode()
        #expect(manager.sectionsRevealedBeforeZenMode == [.hidden])
        #expect(manager.revealGate.isLocked(.hidden), "Zen's hide ended the grant")

        controller.hiddenSections = Set(MenuBarSectionName.allCases)
        // A reveal that asks runs its retry in a task, which keeps the inline capacity it was started under.
        inline { manager.deactivateZenMode(dragging: false) }
        await RevealLockFixture.yield { script.asked > 1 || !controller.shownSections.isEmpty }
        #expect(controller.shownSections.isEmpty, "the locked section stays shut")
        #expect(script.asked == 1, "Zen's end asks for nothing")
    }

    // MARK: Swap

    /// What the swap's stand-ins saw.
    @MainActor
    final class SwapRecorder {
        var toggled = 0
        var refusals = 0
    }

    @Test("During Zen a swap isn't entered, from any caller, and says why; with Zen off it runs")
    func swapRefusedDuringZen() {
        let manager = AppState().menuBarManager
        let seen = SwapRecorder()
        let toggle: @MainActor () -> Bool = {
            seen.toggled += 1
            return true
        }
        let refuse: @MainActor (LocalizedStringResource) -> Void = { _ in seen.refusals += 1 }
        manager.toggleZenMode()
        #expect(!manager.isSwapped)
        #expect(!manager.requestSwap(toggle: toggle, refuse: refuse))
        #expect(seen.toggled == 0)
        #expect(seen.refusals == 1)
        manager.toggleZenMode()
        #expect(manager.requestSwap(toggle: toggle, refuse: refuse))
        #expect(seen.toggled == 1)
        #expect(seen.refusals == 1)
    }

    @Test("During Zen a swap already in force still swaps back: that shows nothing hidden")
    func swapBackAllowedDuringZen() {
        let manager = AppState().menuBarManager
        let seen = SwapRecorder()
        manager.swap.isSwapped = true
        defer { manager.swap.isSwapped = false }
        let toggle: @MainActor () -> Bool = {
            seen.toggled += 1
            return true
        }
        let refuse: @MainActor (LocalizedStringResource) -> Void = { _ in seen.refusals += 1 }
        manager.toggleZenMode()
        let swapped = manager.requestSwap(toggle: toggle, refuse: refuse)
        #expect(swapped)
        #expect(seen.toggled == 1)
        #expect(seen.refusals == 0)
        manager.toggleZenMode()
    }

    // MARK: The triggers any process can send

    @Test("Every trigger that could show or list hidden items is refused during Zen when it would open, never to close")
    func triggerTable() {
        let showing: [ZenTrigger] = [.link(.toggleHidden), .link(.toggleAlwaysHidden), .link(.search), .link(.toggleLayoutEditor), .controlCenter(.toggleHidden)]
            + ZenIntent.allCases.map(ZenTrigger.intent)
        for trigger in showing {
            #expect(ZenTriggerRefusal.refuses(trigger, wouldOpen: true), "\(trigger) would open")
            #expect(!ZenTriggerRefusal.refuses(trigger, wouldOpen: false), "\(trigger) only closes")
        }
        let never: [ZenTrigger] = [.link(.toggleSwap), .link(.toggleApplicationMenus), .link(.toggleZenMode), .link(.openSettings), .link(.itemHints), .controlCenter(.toggleZen)]
        for trigger in never {
            #expect(!ZenTriggerRefusal.refuses(trigger, wouldOpen: true), "\(trigger) shows nothing hidden")
        }
        #expect(showing.count + never.count == SettingsURIAction.allCases.count + ControlCommandObserver.Command.allCases.count + ZenIntent.allCases.count)
    }

    @Test("A link would open its section while it's hidden, and Search and Layout while they're closed")
    func linkWouldOpen() {
        let (appState, controller) = make()
        #expect(ZenTriggerRefusal.linkWouldOpen(.toggleHidden, appState: appState))
        #expect(ZenTriggerRefusal.linkWouldOpen(.search, appState: appState))
        #expect(ZenTriggerRefusal.linkWouldOpen(.toggleLayoutEditor, appState: appState))
        #expect(!ZenTriggerRefusal.linkWouldOpen(.toggleSwap, appState: appState))
        controller.hiddenSections = [.alwaysHidden]
        #expect(!ZenTriggerRefusal.linkWouldOpen(.toggleHidden, appState: appState))
        #expect(ZenTriggerRefusal.linkWouldOpen(.toggleAlwaysHidden, appState: appState))
        controller.hiddenSections = [.hidden]
        #expect(!ZenTriggerRefusal.linkWouldOpen(.toggleAlwaysHidden, appState: appState), "Always Hidden out: the link closes it")
    }

    // MARK: Open Menu Bar Item

    private static func item(_ title: String) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.zen"), title: title, instanceIndex: 0),
            windowID: 701,
            ownerPID: 999_970,
            sourcePID: 999_970,
            bounds: CGRect(x: 1000, y: 0, width: 24, height: 24),
            title: title,
            isOnScreen: true
        )
    }

    @Test("An item is on show only if the section controller puts it in Visible and nothing conceals it")
    func itemIsShown() {
        let controller = RecordingSectionController()
        let item = Self.item("Shown")
        let id = item.uniqueIdentifier
        #expect(!ZenTriggerRefusal.itemIsShown(id, items: [], controller: controller), "an unknown item isn't")
        controller.itemSections[id] = .hidden
        #expect(!ZenTriggerRefusal.itemIsShown(id, items: [item], controller: controller), "in Hidden")
        controller.itemSections[id] = .visible
        #expect(ZenTriggerRefusal.itemIsShown(id, items: [item], controller: controller))
        controller.effectivelyConcealedIdentifiers = [MenuBarItemTag.canonicalPersistentIdentifier(id)]
        #expect(!ZenTriggerRefusal.itemIsShown(id, items: [item], controller: controller), "in Visible but in macOS's overflow")
    }

    @Test("During Zen an open any program asked for is refused when it runs unless the item is on show; the last scan doesn't count")
    func zenRefusesOpen() {
        let (appState, controller) = make()
        // Setup would give the manager its app state; zenRefusesOpen reads the items through it.
        appState.menuBarManager.appState = appState
        let item = Self.item("Stale")
        // The last scan put it in Visible; the controller has moved it to Hidden since.
        appState.itemManager.itemCache[.visible] = [item]
        controller.itemSections[item.uniqueIdentifier] = .hidden
        #expect(!appState.menuBarManager.zenRefusesOpen(item.uniqueIdentifier), "Zen off")
        appState.menuBarManager.toggleZenMode()
        #expect(appState.menuBarManager.zenRefusesOpen(item.uniqueIdentifier))
        controller.itemSections[item.uniqueIdentifier] = .visible
        #expect(!appState.menuBarManager.zenRefusesOpen(item.uniqueIdentifier), "on show")
        appState.menuBarManager.toggleZenMode()
    }

    @Test("Refused only while Zen is on")
    func refusesNow() {
        let (appState, _) = make()
        #expect(!ZenTriggerRefusal.refusesNow(.link(.search), wouldOpen: true, appState: appState))
        appState.menuBarManager.toggleZenMode()
        #expect(ZenTriggerRefusal.refusesNow(.link(.search), wouldOpen: true, appState: appState))
        #expect(throws: ThawIntentError.self) {
            try ThawIntentError.refuseDuringZen(.openItem, wouldOpen: true, appState: appState)
        }
        appState.menuBarManager.toggleZenMode()
    }
}
