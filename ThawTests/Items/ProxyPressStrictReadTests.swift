//
//  ProxyPressStrictReadTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import ApplicationServices
import Foundation
import os.lock
import Testing
import ThawAXCore
@testable import Thaw

/// The process-scoped proxy press (`pressHostedItemByProcess`) reads MenuBarAgent's bar strictly, as the
/// identified hosted press does (#456, #438): an AX error on the bar ends as `.notDispatched`, a child whose
/// PID can't be read refuses the press rather than being skipped, and a child whose own children can't be
/// read is pressed alone.
@Suite("Strict bar reads in the process-scoped proxy press")
struct ProxyPressStrictReadTests {
    private typealias Executor = InProcessPressExecutor

    private static let sourcePID: pid_t = 57_201
    private static let otherPID: pid_t = 57_202

    /// A test's children answer, kept `Sendable` until a reader hands it to the executor.
    private static func raw(_ answer: AXReadResult<[AXElement]>) -> AXReadResult<[AXUIElement]> {
        switch answer {
        case let .value(elements): .value(elements.map(\.raw))
        case .absent: .absent
        case let .error(status): .error(status)
        }
    }

    /// MenuBarAgent's bar: another app's item, then two of the source's, in bar order.
    private struct ProxyBar {
        let bar = AXElement(AXUIElementCreateApplication(57_200))
        let other = AXElement(AXUIElementCreateApplication(ProxyPressStrictReadTests.otherPID))
        let first = AXElement(AXUIElementCreateApplication(57_203))
        let second = AXElement(AXUIElementCreateApplication(57_204))
        let leaf = AXElement(AXUIElementCreateApplication(57_205))
        let barChildrenReads = OSAllocatedUnfairLock(initialState: 0)
        let pressed = OSAllocatedUnfairLock(initialState: [[AXElement]]())
        let unreadChildrenLogs = OSAllocatedUnfairLock(initialState: 0)

        /// Presses the source's items by process. `firstPID` is what the first of the source's items answers for
        /// its PID; `accepts` says which candidate lists take the press.
        func press(
            hasBar: Bool = true,
            barChildren: AXReadResult<[AXElement]>? = nil,
            firstPID: AXReadResult<pid_t> = .value(ProxyPressStrictReadTests.sourcePID),
            firstChildren: AXReadResult<[AXElement]> = .absent,
            secondChildren: AXReadResult<[AXElement]> = .absent,
            accepts: @escaping @Sendable ([AXElement]) -> Bool = { _ in true }
        ) async -> PressDispatchOutcome {
            let world = self
            let hooks = Executor.TestHooks(
                pressResolved: { candidates, _, _, _ in
                    let elements = candidates.map(AXElement.init)
                    world.pressed.withLock { $0.append(elements) }
                    return accepts(elements) ? .pressed : .notPressed
                },
                barReader: Executor.BarReader(
                    extrasBar: { _, _ in nil },
                    hostedBar: { _ in hasBar ? world.bar.raw : nil },
                    children: { element in
                        if CFEqual(element, world.bar.raw) {
                            world.barChildrenReads.withLock { $0 += 1 }
                            return ProxyPressStrictReadTests.raw(barChildren ?? .value([world.other, world.first, world.second]))
                        }
                        if CFEqual(element, world.first.raw) { return ProxyPressStrictReadTests.raw(firstChildren) }
                        return CFEqual(element, world.second.raw) ? ProxyPressStrictReadTests.raw(secondChildren) : .absent
                    },
                    pid: { element in
                        if CFEqual(element, world.other.raw) { return .value(ProxyPressStrictReadTests.otherPID) }
                        return CFEqual(element, world.first.raw) ? firstPID : .value(ProxyPressStrictReadTests.sourcePID)
                    }
                ),
                loggedUnreadHostedChildren: { world.unreadChildrenLogs.withLock { $0 += 1 } }
            )
            return await Executor.$testHooks.withValue(hooks) {
                await Executor.pressHostedItemByProcess(
                    sourcePID: ProxyPressStrictReadTests.sourcePID,
                    authorization: .unconstrained()
                )
            }
        }
    }

    @Test("A readable bar presses the source's first item that accepts, in bar order, and never another app's")
    func readableBarPressesFirstAcceptingItem() async {
        let world = ProxyBar()
        #expect(await world.press() == .delivered(reactionObserved: false))
        #expect(world.pressed.withLock { $0 } == [[world.first]], "the first of the source's items takes the press")

        world.pressed.withLock { $0 = [] }
        let first = world.first
        let declined = await world.press(accepts: { $0 != [first] })
        #expect(declined == .delivered(reactionObserved: false))
        #expect(world.pressed.withLock { $0 } == [[world.first], [world.second]], "a list that declines passes to the next")

        world.pressed.withLock { $0 = [] }
        #expect(await world.press(firstChildren: .value([world.leaf])) == .delivered(reactionObserved: false))
        #expect(world.pressed.withLock { $0 } == [[world.leaf, world.first]], "an item's own children come before it")
        #expect(world.unreadChildrenLogs.withLock { $0 } == 0, "children that read log nothing")
    }

    @Test("An unreadable bar ends as not dispatched, its children read through the strict read")
    func unreadableBarIsNotDispatched() async {
        let world = ProxyBar()
        #expect(await world.press(hasBar: false) == .notDispatched, "no bar, no press, as before")
        #expect(world.barChildrenReads.withLock { $0 } == 0)

        let failed = await world.press(barChildren: .error(.cannotComplete))
        #expect(failed == .notDispatched, "an AX error on the bar's children fails closed")
        #expect(world.barChildrenReads.withLock { $0 } == 1, "the bar's children are read through the strict read")
        #expect(world.pressed.withLock { $0 }.isEmpty, "neither presses")
    }

    @Test("A source item whose own children can't be read is pressed alone, with the unread-children log")
    func unreadableItemChildrenPressTheItemAlone() async {
        let world = ProxyBar()
        let unread = await world.press(firstChildren: .error(.cannotComplete))
        #expect(unread == .delivered(reactionObserved: false), "the item still takes the press")
        #expect(world.pressed.withLock { $0 } == [[world.first]], "the candidates are exactly the item")
        #expect(world.unreadChildrenLogs.withLock { $0 } == 1, "the unread children are logged")
    }

    @Test("The unread-children line is logged only for a list the press reaches (#438)")
    func unreadChildrenLoggedOnlyWhenReached() async {
        let world = ProxyBar()
        let unread = AXReadResult<[AXElement]>.error(.cannotComplete)
        #expect(await world.press(secondChildren: unread) == .delivered(reactionObserved: false))
        #expect(world.pressed.withLock { $0 } == [[world.first]], "the first item takes the press")
        #expect(world.unreadChildrenLogs.withLock { $0 } == 0, "the second item's list is never reached, so nothing is logged")

        world.pressed.withLock { $0 = [] }
        let first = world.first
        let reached = await world.press(secondChildren: unread, accepts: { $0 != [first] })
        #expect(reached == .delivered(reactionObserved: false))
        #expect(world.pressed.withLock { $0 } == [[world.first], [world.second]], "the second item is pressed alone")
        #expect(world.unreadChildrenLogs.withLock { $0 } == 1, "a reached list with unread children logs once")
    }

    @Test("A child whose PID can't be read refuses the press instead of skipping to another of the app's items")
    func unreadableChildPIDRefuses() async {
        let world = ProxyBar()
        // The fixture: with the first child out of the way, the press goes to the source's second item.
        let skipped = await world.press(firstPID: .value(Self.otherPID))
        #expect(skipped == .delivered(reactionObserved: false))
        #expect(world.pressed.withLock { $0 } == [[world.second]], "skipping the first presses the app's second item")

        world.pressed.withLock { $0 = [] }
        let refused = await world.press(firstPID: .error(.invalidUIElement))
        #expect(refused == .notDispatched, "a child whose PID can't be read could be the source's first item")
        #expect(world.pressed.withLock { $0 }.isEmpty, "nothing is pressed, not the second item")
    }
}
