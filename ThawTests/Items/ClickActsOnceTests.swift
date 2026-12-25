//
//  ClickActsOnceTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import ApplicationServices
@preconcurrency import CoreGraphics
import Foundation
import MenuBarModel
import os.lock
import Testing
import ThawAXCore
@testable import Thaw

/// One click from the user reaches an item's app once. A toggle opens no window, so Rebrab can't see that a press worked:
/// following it with a real click would switch the toggle straight back.
///
/// Every sink here is a counter. Nothing real is pressed, posted or warped.
@MainActor
@Suite("One click acts once", .serialized, .scratchDefaults)
struct ClickActsOnceTests {
    /// What reached the fixture's app, in order.
    enum Action: Equatable, Sendable { case press, click, showMenu, siblingPress, waitForDrawn }

    enum Placement: CaseIterable { case drawn, concealed }

    /// Where the person clicks: a result in Search, or a tile in the Rebrab Bar.
    enum Origin: CaseIterable { case search, bar }

    /// How the fixture's app answers.
    struct App: Sendable {
        /// What `AXPress` returns, from either the item's own bar or the drawn element.
        var press: AXError = .success
        /// Whether a posted click can be sent: false stands for a bar with no seat for the item, or a spent budget.
        var canClick = true
        /// Whether the posted click's acknowledgment arrives.
        var acknowledges = true
        /// What makes the app show a window.
        var reactsTo: [Action] = []
        /// What `AXShowMenu` returns. AppKit's status items answer only `AXPress`.
        var showMenu: AXError = .actionUnsupported
        var isElectron = false
        /// Whether the app has a second item, which a click must be able to tell from this one.
        var hasSibling = false
        /// The second item's title.
        var siblingTitle = "Other"
        /// Whether macOS draws the item where a click can find it.
        var hasSeat = true
        /// Whether the item lists a menu before anyone opens it.
        var hasMenu = false
        /// Whether macOS draws the item in time once it is revealed.
        var isDrawn = true
        /// Whether each wait for that counts among the actions.
        var logsWaits = false
        /// The windows the app has open at menu level.
        var openMenus: Set<CGWindowID> = []
    }

    nonisolated private static let activeDisplay: CGDirectDisplayID = 77
    nonisolated private static let pid: pid_t = 4343
    nonisolated private static let bar = AXElement(AXUIElementCreateApplication(1))
    nonisolated private static let element = AXElement(AXUIElementCreateApplication(pid))
    nonisolated private static let siblingElement = AXElement(AXUIElementCreateApplication(pid + 1))

    static func item(bundle: String = "com.example.toggle", title: String = "Toggle") -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string(bundle), title: title, windowID: 56, instanceIndex: 0),
            windowID: 56, ownerPID: pid, sourcePID: pid,
            bounds: CGRect(x: 900, y: 2, width: 28, height: 24), title: title, isOnScreen: true
        )
    }

    private static func sibling(of item: MenuBarItem, title: String) -> MenuBarItem {
        let index = title == item.tag.title ? 1 : 0
        let tag = MenuBarItemTag(namespace: item.tag.namespace, title: title, windowID: 57, instanceIndex: index)
        let bounds = item.bounds.offsetBy(dx: -40, dy: 0)
        return MenuBarItem(
            tag: tag, windowID: 57, ownerPID: pid, sourcePID: pid, bounds: bounds, title: title, isOnScreen: true
        )
    }

    static func world(_ item: MenuBarItem, _ placement: Placement) throws -> AppState {
        let state = AppState()
        state.itemManager.appState = state
        let defaults = try RevealLockFixture.defaults()
        let gate = RevealLockFixture.gate(RevealLockScript(), RevealLockClock(), defaults, locking: [])
        state.menuBarManager.revealGate = gate
        let controller = RebrabSectionController(
            context: nil, hider: NativeOverflowRoundTwoTests.Hider(), defaults: defaults, ownBundleIDs: []
        )
        let section: MenuBarSectionName = placement == .drawn ? .visible : .hidden
        controller.setSection(section, item: item)
        state.menuBarManager.sectionController = controller
        state.itemManager.itemCache[section] = [item]
        gate.attach(state.menuBarManager)
        return state
    }

    private static func hooks(for item: MenuBarItem) -> MenuBarItemDirectPresser.DirectPressHooks {
        let bounds = item.bounds, title = item.tag.title
        return MenuBarItemDirectPresser.DirectPressHooks(
            isTrusted: { true },
            hitElement: { _ in (element.raw, pid) },
            treeReader: {
                AXStatusItemMatch.HitTestTreeReader<AXUIElement>(
                    isEqual: { CFEqual($0, $1) },
                    role: { CFEqual($0, bar.raw) ? .value(kAXMenuBarRole) : .value(kAXMenuBarItemRole) },
                    parent: { CFEqual($0, bar.raw) ? .absent : .value(bar.raw) },
                    pid: { _ in .value(pid) },
                    children: { CFEqual($0, bar.raw) ? .value([element.raw]) : .value([]) },
                    axFrame: { _ in .value(bounds) },
                    position: { _ in .value(bounds.origin) },
                    size: { _ in .value(bounds.size) },
                    applicationElement: { AXUIElementCreateApplication($0) },
                    extrasBar: { _ in .value(bar.raw) },
                    extractLabels: { found, _, _ in
                        .labels(CFEqual(found, element.raw) ? AXRawElementLabels(title: title) : AXRawElementLabels())
                    },
                    setMessagingTimeout: { _, _ in .success },
                    now: { .now }
                )
            }
        )
    }

    /// One plain left click from the user on `item`, and what reached its app.
    static func click(
        _ item: MenuBarItem, in state: AppState, app: App = App(), button: CGMouseButton = .left, from origin: Origin = .search
    ) async -> (outcome: MenuBarItemActivationOutcome, actions: [Action]) {
        let manager = state.itemManager
        let actions = OSAllocatedUnfairLock(initialState: [Action]())
        let listed = app.hasSibling ? [item, sibling(of: item, title: app.siblingTitle)] : [item]
        let drawn = app.hasSeat ? [MenuBarAgentWindow.Entry(ownerPID: pid, frame: item.bounds)] : []
        let reader = ClickBoundsRead.TestReader(
            ownApp: { _ in listed },
            everyApp: { listed },
            drawnBar: { drawn },
            displays: { [CGRect(x: 0, y: 0, width: 1440, height: 900)] }
        )
        let answer: @Sendable (Action, AXError) -> AXError = { action, result in
            // An app that rejects the action never ran it. One that times out may have.
            if result == .success || result == .cannotComplete { actions.withLock { $0.append(action) } }
            return result
        }
        let executor = InProcessPressExecutor.TestHooks(
            extrasBarChildren: { _ in
                listed.map { listedItem in
                    let own = listedItem.uniqueIdentifier == item.uniqueIdentifier ? element.raw : siblingElement.raw
                    let labels = AXRawElementLabels(title: listedItem.tag.title)
                    return InProcessPressBarChild(element: own, pid: pid, labels: labels, candidates: [own])
                }
            },
            pressElement: { pressed, action, _, mayCommit in
                let isOwn = CFEqual(pressed, element.raw)
                return AXPrimitives.press(
                    mayCommit: mayCommit,
                    perform: {
                        action == kAXPressAction ? answer(isOwn ? .press : .siblingPress, app.press) : answer(.showMenu, app.showMenu)
                    },
                    ownerPID: { pid }
                )
            }
        )
        let runner: @Sendable (
            MenuBarItemManager.EventContinuationContext, MenuBarItemManager.EventContinuationState
        ) async throws -> Void = { context, state in
            let tap = manager.makeInertEntryEventTapForTesting(context: context, state: state)
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                state.outcome.setContinuation(continuation)
                MenuBarItemManager.$entryTapPostOverride.withValue({ actions.withLock { $0.append(.click) } }) {
                    _ = tap.invokeCallbackForTesting(context.entryEvent)
                }
                guard state.didPost.withLock({ $0 }) else { return }
                if app.acknowledges {
                    _ = tap.invokeCallbackForTesting(context.exitEvent)
                } else {
                    state.outcome.settle(.failure(MenuBarItemManager.EventError.eventOperationTimeout(item)))
                }
            }
        }
        let waitForDrawn: @MainActor @Sendable (pid_t) async -> Bool = { _ in
            if app.logsWaits { actions.withLock { $0.append(.waitForDrawn) } }
            return app.isDrawn
        }
        let quiet = MenuBarItemManager.SyntheticPointerHook(warp: { _ in }, hide: {}, show: {}, settle: {})
        let performClick: @MainActor () async -> MenuBarItemActivationOutcome = {
            switch origin {
            case .search:
                await manager.clickConcealedItem(item: item, with: button, on: activeDisplay)
            case .bar:
                await ThawBarItemView.performClick(
                    item: item,
                    button: button,
                    displayID: activeDisplay,
                    foldedOrigin: false,
                    itemManager: manager
                ) {}
            }
        }
        let outcome = await ConcealedPress.$skipInputPause.withValue(true) {
            await ConcealedPress.$activeMenuBarDisplayID.withValue({ activeDisplay }) {
                await ConcealedPress.$ownerMenuWindowIDs.withValue({ _ in app.openMenus }) {
                    await ConcealedPress.$checkAnyMenuOpen.withValue({ false }) {
                        await ConcealedPress.$waitForDrawn.withValue(waitForDrawn) {
                            await ClickBoundsRead.$testReader.withValue(reader) {
                                await MenuBarItemDirectPresser.$testHooks.withValue(hooks(for: item)) {
                                    await AXItemPresser.$performActionOverride.withValue({ _, _ in answer(.press, app.press) }) {
                                        await InProcessPressExecutor.$testHooks.withValue(executor) {
                                            await MenuBarItemManager.$syntheticBudgetOverride.withValue({ app.canClick }) {
                                                await MenuBarItemManager.$syntheticPointerOverride.withValue(quiet) {
                                                    await MenuBarItemManager.$sessionEventPostOverride.withValue({ _ in }) {
                                                        await MenuBarItemManager.$eventContinuationRunnerOverride.withValue(runner) {
                                                            await answering(app, after: actions, performClick)
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        return (outcome, actions.withLock { $0 })
    }

    /// The app as Rebrab sees it: whether it lists a menu, is an Electron app, and shows a window after its last action.
    private static func answering(
        _ app: App,
        after actions: OSAllocatedUnfairLock<[Action]>,
        _ performClick: @MainActor () async -> MenuBarItemActivationOutcome
    ) async -> MenuBarItemActivationOutcome {
        let reaction: @Sendable () -> ClickReactionVerifier.Reaction = {
            guard let last = actions.withLock({ $0.last }), app.reactsTo.contains(last) else { return .unobserved }
            return .openedInterface(1)
        }
        return await MenuBarAXQueries.$statusItemsHaveMenusOverride.withValue({ _ in app.hasMenu }) {
            await ConcealedPress.$isElectron.withValue({ _ in app.isElectron }) {
                await ClickReactionVerifier.$reactionOverride.withValue(reaction) {
                    await performClick()
                }
            }
        }
    }

    // MARK: Exactly once

    @Test("A toggle that takes the press and opens no window is switched once", arguments: Placement.allCases, Origin.allCases)
    func aToggleIsSwitchedOnce(placement: Placement, origin: Origin) async throws {
        let item = Self.item()
        let result = try await Self.click(item, in: Self.world(item, placement), from: origin)
        #expect(result.actions.count == 1, "\(placement), \(origin): \(result.actions)")
        #expect(result.outcome == .completed(reactionObserved: false))
    }

    @Test("An app that takes the press and ignores it still gets the click", arguments: Placement.allCases, Origin.allCases)
    func anAppThatIgnoresThePressGetsTheClick(placement: Placement, origin: Origin) async throws {
        let item = Self.item(bundle: "com.example.ignores-press")
        let result = try await Self.click(item, in: Self.world(item, placement), app: App(reactsTo: [.click]), from: origin)
        #expect(result.actions == [.click], "\(placement), \(origin)")
        #expect(result.outcome == .completed(reactionObserved: true), "\(placement), \(origin)")
    }

    @Test("When no click can be sent, the press stands in, once", arguments: Placement.allCases)
    func aClickThatCannotBeSentBecomesOnePress(placement: Placement) async throws {
        let item = Self.item(bundle: "com.example.no-seat")
        let result = try await Self.click(item, in: Self.world(item, placement), app: App(canClick: false))
        #expect(result.actions == [.press], "\(placement)")
        #expect(result.outcome == .completed(reactionObserved: false))
    }

    @Test("A press that timed out may have worked, so nothing follows it", arguments: Placement.allCases)
    func aTimedOutPressIsNotRepeated(placement: Placement) async throws {
        let item = Self.item(bundle: "com.example.slow")
        let result = try await Self.click(item, in: Self.world(item, placement), app: App(press: .cannotComplete, canClick: false))
        #expect(result.actions == [.press], "\(placement)")
    }

    @Test("A click sent without an acknowledgment is not followed by a press", arguments: Placement.allCases)
    func anUnacknowledgedClickIsNotFollowedByAPress(placement: Placement) async throws {
        let item = Self.item(bundle: "com.example.no-answer")
        let state = try Self.world(item, placement)
        let result = await Self.click(item, in: state, app: App(acknowledges: false))
        #expect(result.actions == [.click], "\(placement)")
        // A failure would tell a script to try again.
        #expect(result.outcome == .completed(reactionObserved: false), "\(placement)")
        #expect(await Self.click(item, in: state, app: App(acknowledges: false)).actions == [.press], "\(placement)")
    }

    // MARK: Which way goes first

    @Test("An item that lists a menu is pressed, so the pointer stays put, until a press shows nothing",
          arguments: Placement.allCases, Origin.allCases)
    func aMenuItemIsPressed(placement: Placement, origin: Origin) async throws {
        let item = Self.item(bundle: "com.example.menu")
        let state = try Self.world(item, placement)
        #expect(await Self.click(item, in: state, app: App(hasMenu: true), from: origin).actions == [.press])
        #expect(await Self.click(item, in: state, app: App(hasMenu: true), from: origin).actions == [.click])
    }

    @Test("A right click on an item that lists a menu is still one real click")
    func aRightClickIgnoresTheMenu() async throws {
        let item = Self.item(bundle: "com.example.menu-right")
        let result = try await Self.click(item, in: Self.world(item, .drawn), app: App(hasMenu: true), button: .right)
        #expect(result.actions == [.click])
    }

    @Test("An item a press opened before is pressed, until two quick clicks in a row show nothing",
          arguments: Placement.allCases)
    func aLearnedPressGoesFirst(placement: Placement) async throws {
        let item = Self.item(bundle: "com.example.learned-press")
        let state = try Self.world(item, placement)
        let manager = state.itemManager
        manager.learnedOpenMethods.record(.pressInPlace, for: manager.openMethodIdentity(for: item), clickedWith: .left)
        // Closing a panel shows nothing either, so one unseen press isn't enough.
        for app in [App(), App(reactsTo: [.press]), App(), App()] {
            #expect(await Self.click(item, in: state, app: app).actions == [.press])
        }
        #expect(await Self.click(item, in: state).actions == [.click])
    }

    @Test("An app that lists a menu but ignores presses costs one click, then takes every real click", arguments: Placement.allCases)
    func aPressThatNeverWorksIsNotTriedAgain(placement: Placement) async throws {
        let item = Self.item(bundle: "com.example.menu-ignores-press")
        let state = try Self.world(item, placement)
        let app = App(reactsTo: [.click], hasMenu: true)
        var actions = [Action]()
        for _ in 0 ..< 4 { actions += await Self.click(item, in: state, app: app).actions }
        #expect(actions == [.press, .click, .click, .click], "\(placement)")
    }

    @Test("Once a real click opened an item, clicking it closed and open again never tries a press", arguments: Placement.allCases)
    func aWorkingClickIsNeverReplaced(placement: Placement) async throws {
        let item = Self.item(bundle: "com.example.click-only")
        let state = try Self.world(item, placement)
        for app in [App(reactsTo: [.click]), App(), App(reactsTo: [.click]), App(), App(reactsTo: [.click])] {
            #expect(await Self.click(item, in: state, app: app).actions == [.click], "\(placement)")
        }
    }

    @Test("An Electron item is pressed, and one that ignores presses opens on the next click and every one after",
          arguments: Placement.allCases)
    func electronItems(placement: Placement) async throws {
        let silent = Self.item(bundle: "com.example.electron-toggle")
        var state = try Self.world(silent, placement)
        var actions = [Action]()
        for _ in 0 ..< 4 { actions += await Self.click(silent, in: state, app: App(isElectron: true)).actions }
        #expect(actions == [.press, .click, .press, .press], "a click the app ignored is tried less often")

        let ignoring = Self.item(bundle: "com.example.electron-ignores-press")
        state = try Self.world(ignoring, placement)
        actions = []
        for _ in 0 ..< 4 {
            actions += await Self.click(ignoring, in: state, app: App(reactsTo: [.click], isElectron: true)).actions
        }
        #expect(actions == [.press, .click, .click, .click])
    }

    @Test("A slow first menu costs clicks for the session, not for later ones", arguments: Placement.allCases)
    func aSlowMenuIsNotHeldAgainstTheApp(placement: Placement) async throws {
        let item = Self.item(bundle: "com.example.slow-menu")
        let state = try Self.world(item, placement)
        let app = App(reactsTo: [.click], hasMenu: true)
        for _ in 0 ..< 4 { _ = await Self.click(item, in: state, app: app) }
        let manager = state.itemManager
        #expect(manager.learnedOpenMethods.method(for: manager.openMethodIdentity(for: item)) == nil)
    }

    @Test("A press that stood in for a click that couldn't be sent changes nothing about the next click", arguments: Placement.allCases)
    func aStandInTeachesNothing(placement: Placement) async throws {
        let item = Self.item(bundle: "com.example.stand-in")
        let state = try Self.world(item, placement)
        #expect(await Self.click(item, in: state, app: App(reactsTo: [.click])).actions == [.click])
        for _ in 0 ..< 3 {
            #expect(await Self.click(item, in: state, app: App(canClick: false, reactsTo: [.click])).actions == [.press])
        }
        #expect(await Self.click(item, in: state, app: App(reactsTo: [.click])).actions == [.click])
    }

    @Test("A click that stood in for a press that couldn't be sent leaves the item on the press", arguments: Placement.allCases)
    func aStandInClickTeachesNothing(placement: Placement) async throws {
        let item = Self.item(bundle: "com.example.press-unsent")
        let state = try Self.world(item, placement)
        let app = App(reactsTo: [.press, .click], hasMenu: true)
        #expect(await Self.click(item, in: state, app: app).actions == [.press])
        let unsent = App(press: .actionUnsupported, reactsTo: [.press, .click], hasMenu: true)
        #expect(await Self.click(item, in: state, app: unsent).actions == [.click])
        #expect(await Self.click(item, in: state, app: app).actions == [.press])
    }

    @Test("A cancelled wait says nothing about the app")
    func aCancelledClickTeachesNothing() async throws {
        let item = Self.item(bundle: "com.example.cancelled")
        let manager = try Self.world(item, .drawn).itemManager
        await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            manager.rememberClick(
                on: item,
                via: .revealAndClick,
                seen: false,
                isStandIn: false,
                button: .left,
                fromAnotherDisplay: false,
                modified: false
            )
        }.value
        #expect(await manager.plannedOpenMethod(for: item, button: .left, modifiers: [], onAnotherDisplay: false) == nil)
    }

    @Test("Closing an open menu with a press the app is slow to answer is not reported as a failure")
    func aSlowCloseIsNotAFailure() async throws {
        let item = Self.item(bundle: "com.example.open-menu")
        let state = try Self.world(item, .concealed)
        state.itemManager.menusOpenedByClick[item.canonicalIdentifier] = [5]
        let result = await Self.click(item, in: state, app: App(press: .cannotComplete, openMenus: [5]))
        #expect(result.actions == [.press])
        #expect(result.outcome == .completed(reactionObserved: false))
    }

    // MARK: Telling an app's items apart

    @Test("A hidden item that a click can't tell from its app's other item is pressed by its own label")
    func aHiddenItemWithoutASeatIsPressed() async throws {
        let item = Self.item(bundle: "com.example.two-items")
        let result = try await Self.click(item, in: Self.world(item, .concealed), app: App(hasSibling: true, hasSeat: false))
        #expect(result.actions == [.press])
        #expect(result.outcome == .completed(reactionObserved: false))
    }

    @Test("A drawn item that nothing can tell from its app's other item is refused")
    func aDrawnItemWithoutASeatIsRefused() async throws {
        let item = Self.item(bundle: "com.example.two-drawn-items")
        let state = try Self.world(item, .drawn)
        let result = await ConcealedPress.$identityNotice.withValue({ _ in }) {
            await Self.click(item, in: state, app: App(hasSibling: true, hasSeat: false))
        }
        #expect(result.actions.isEmpty)
        #expect(result.outcome == .identityUnverified)
    }

    @Test("A hidden item with the same title as its app's other item is refused, and the refusal is shown once")
    func aHiddenDuplicateIsRefused() async throws {
        let item = Self.item(bundle: "com.example.duplicates")
        let state = try Self.world(item, .concealed)
        let notices = OSAllocatedUnfairLock(initialState: 0)
        let app = App(hasSibling: true, siblingTitle: item.tag.title, hasSeat: false)
        let result = await ConcealedPress.$identityNotice.withValue({ _ in notices.withLock { $0 += 1 } }) {
            await Self.click(item, in: state, app: app)
        }
        #expect(result.actions.isEmpty)
        #expect(result.outcome == .identityUnverified)
        #expect(notices.withLock { $0 } == 1)
    }

    // MARK: Right clicks

    @Test("A menu asked for in place is never followed by a click, and right-clicking again right away sends the click",
          arguments: [AXError.success, .cannotComplete])
    func anInPlaceMenuIsNotFollowed(answer: AXError) async throws {
        let item = Self.item(bundle: "com.example.ignores-show-menu")
        let state = try Self.world(item, .concealed)
        let app = App(reactsTo: [.click], showMenu: answer)
        let first = await Self.click(item, in: state, app: app, button: .right, from: .bar)
        #expect(first.actions == [.showMenu])
        #expect(first.outcome == .completed(reactionObserved: false))
        // The click worked, so later right clicks start with it.
        for _ in 0 ..< 3 {
            #expect(await Self.click(item, in: state, app: app, button: .right, from: .bar).actions == [.click])
        }
    }

    @Test("When the real right click can't be sent, or can't tell the item from another, the menu in place is asked for again",
          arguments: [App(canClick: false, showMenu: .success), App(showMenu: .success, hasSibling: true, hasSeat: false)])
    func aRightClickAlwaysHasAFallback(app: App) async throws {
        let item = Self.item(bundle: "com.example.slow-in-place-menu")
        let state = try Self.world(item, .concealed)
        // Its menu wasn't seen, so the next right click is the real one.
        #expect(await Self.click(item, in: state, app: App(showMenu: .success), button: .right).actions == [.showMenu])
        for _ in 0 ..< 2 {
            #expect(await Self.click(item, in: state, app: app, button: .right).actions == [.showMenu])
        }
    }

    @Test("Right-clicking an item while it is drawn doesn't change how its menu opens once it is hidden")
    func aVisibleRightClickTeachesNothing() async throws {
        let item = Self.item(bundle: "com.example.moved-to-hidden")
        let state = try Self.world(item, .drawn)
        // The click is seen working, which would make it the way to go if it counted.
        let app = App(reactsTo: [.click, .showMenu], showMenu: .success)
        #expect(await Self.click(item, in: state, app: app, button: .right).actions == [.click])
        state.menuBarManager.sectionController.setSection(.hidden, item: item)
        state.itemManager.itemCache[.visible] = []
        state.itemManager.itemCache[.hidden] = [item]
        #expect(await Self.click(item, in: state, app: app, button: .right).actions == [.showMenu])
    }

    @Test("An item that shows its menu in place keeps doing so")
    func anInPlaceMenuThatShowsIsKept() async throws {
        let item = Self.item(bundle: "com.example.shows-menu-well")
        let state = try Self.world(item, .concealed)
        let app = App(reactsTo: [.showMenu], showMenu: .success)
        for _ in 0 ..< 2 {
            #expect(await Self.click(item, in: state, app: app, button: .right, from: .bar).actions == [.showMenu])
        }
    }

    @Test("Clicking again right after a click that showed nothing tries the press, less often once that showed nothing",
          arguments: Placement.allCases)
    func aRepeatedClickTriesThePress(placement: Placement) async throws {
        let item = Self.item(bundle: "com.example.ignores-clicks")
        let state = try Self.world(item, placement)
        #expect(await Self.click(item, in: state).actions == [.click])
        #expect(await Self.click(item, in: state).actions == [.press])
        for expected in [Action.click, .click, .press] {
            #expect(await Self.click(item, in: state).actions == [expected])
        }
    }

    @Test("Right clicks, clicks from another display and clicks with modifiers teach a plain left click nothing")
    func onlyPlainLeftClicksTeach() async throws {
        let item = Self.item(bundle: "com.example.teaches-nothing")
        let manager = try Self.world(item, .drawn).itemManager
        for (button, elsewhere, modified) in [(CGMouseButton.right, false, false), (.left, true, false), (.left, false, true)] {
            manager.rememberClick(
                on: item,
                via: .revealAndClick,
                seen: false,
                isStandIn: false,
                button: button,
                fromAnotherDisplay: elsewhere,
                modified: modified
            )
        }
        let planned = await manager.plannedOpenMethod(for: item, button: .left, modifiers: [], onAnotherDisplay: false)
        #expect(planned == nil)
    }

    @Test("A right click is one real click, and a menu that wasn't seen isn't a failure",
          arguments: Placement.allCases, Origin.allCases)
    func aRightClickIsOneClick(placement: Placement, origin: Origin) async throws {
        let item = Self.item(bundle: "com.example.right")
        let result = try await Self.click(item, in: Self.world(item, placement), button: .right, from: origin)
        #expect(result.actions == [.click], "\(placement), \(origin)")
        #expect(result.outcome == .completed(reactionObserved: false), "\(placement), \(origin)")
    }

    @Test("A hidden item is clicked after the wait for macOS to draw it, even one that ran out",
          arguments: [CGMouseButton.left, .right], [true, false])
    func aRevealedItemIsDrawnBeforeItsClick(button: CGMouseButton, isDrawn: Bool) async throws {
        let item = Self.item(bundle: "com.example.slow-to-draw")
        let app = App(isDrawn: isDrawn, logsWaits: true)
        let result = try await Self.click(item, in: Self.world(item, .concealed), app: app, button: button, from: .bar)
        #expect(result.actions == [.waitForDrawn, .click])
    }
}
