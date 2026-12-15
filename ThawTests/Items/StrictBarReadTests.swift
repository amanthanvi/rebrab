//
//  StrictBarReadTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import ApplicationServices
import CoreGraphics
import Foundation
import MenuBarModel
import os.lock
import Testing
import ThawAXCore
@testable import Thaw

/// The in-process executor's live bar paths read children and child PIDs strictly: an AX error on
/// the bar ends the press as `.notDispatched`, as the lenient reads' empty answer did, and never
/// presses. An AX error on an identified hosted child's own children presses the child alone.
@Suite("Strict bar reads in the in-process executor")
struct StrictBarReadTests {
    private typealias Executor = InProcessPressExecutor

    private static let ownPID: pid_t = 56_101
    private static let hostedPID: pid_t = 56_201
    private static let otherPID: pid_t = 56_202

    private static func match(bundle: String, title: String, windowID: CGWindowID, pid: pid_t) -> AXStatusItemMatch {
        let item = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string(bundle), title: title, windowID: windowID, instanceIndex: 0),
            windowID: windowID,
            ownerPID: pid,
            sourcePID: pid,
            bounds: CGRect(x: 900, y: 2, width: 28, height: 24),
            title: title,
            isOnScreen: true
        )
        return AXStatusItemMatch(item: item, hasKnownSiblings: false, hasDuplicateSiblingTitle: false)
    }

    /// A test's children answer, kept `Sendable` until a reader hands it to the executor.
    private static func raw(_ answer: AXReadResult<[AXElement]>) -> AXReadResult<[AXUIElement]> {
        switch answer {
        case let .value(elements): .value(elements.map(\.raw))
        case .absent: .absent
        case let .error(status): .error(status)
        }
    }

    /// Labels that title `titled` and leave every other element unlabeled.
    private static func labelReader(titled: AXElement, title: String) -> @Sendable () -> AXLabelReader {
        {
            AXLabelReader(
                stringAttribute: { element, attribute in
                    CFEqual(element, titled.raw) && attribute == kAXTitleAttribute ? .value(title) : .absent
                },
                children: { _ in .absent },
                setMessagingTimeout: { _, _ in .success }
            )
        }
    }

    @Test("An own-app bar's children read error ends as not dispatched, through the strict read")
    func ownAppChildrenErrorFailsClosed() async {
        let bar = AXElement(AXUIElementCreateApplication(56_100))
        let child = AXElement(AXUIElementCreateApplication(Self.ownPID))
        let match = Self.match(bundle: "com.example.own", title: "Alpha", windowID: 561, pid: Self.ownPID)
        let childrenReads = OSAllocatedUnfairLock(initialState: 0)
        let presses = OSAllocatedUnfairLock(initialState: 0)
        func press(children: AXReadResult<[AXElement]>) async -> PressDispatchOutcome {
            let hooks = Executor.TestHooks(
                labelReader: Self.labelReader(titled: child, title: "Alpha"),
                pressElement: { _, _, _, _ in
                    presses.withLock { $0 += 1 }
                    return .pressed
                },
                barReader: Executor.BarReader(
                    extrasBar: { _, _ in bar.raw },
                    hostedBar: { _ in nil },
                    children: { element in
                        guard CFEqual(element, bar.raw) else { return .absent }
                        childrenReads.withLock { $0 += 1 }
                        return Self.raw(children)
                    },
                    pid: { _ in .value(Self.ownPID) }
                )
            )
            return await Executor.$testHooks.withValue(hooks) {
                await Executor.pressStatusItem(
                    pid: Self.ownPID,
                    match: match,
                    action: kAXPressAction,
                    authorization: .unconstrained()
                )
            }
        }

        let answered = await press(children: .value([child]))
        #expect(answered == .delivered(reactionObserved: false), "control: the reader drives the live path")
        #expect(presses.withLock { $0 } == 1)

        childrenReads.withLock { $0 = 0 }
        let failed = await press(children: .error(.cannotComplete))
        #expect(failed == .notDispatched, "an AX error on the bar's children fails closed, as before")
        #expect(childrenReads.withLock { $0 } == 1, "the bar's children are read through the strict read")
        #expect(presses.withLock { $0 } == 1, "nothing more is pressed")
    }

    /// A hosted bar holding the target and one sibling of another process.
    private struct HostedBar {
        let bar = AXElement(AXUIElementCreateApplication(56_200))
        let target = AXElement(AXUIElementCreateApplication(StrictBarReadTests.hostedPID))
        let sibling = AXElement(AXUIElementCreateApplication(StrictBarReadTests.otherPID))
        let leaf = AXElement(AXUIElementCreateApplication(56_203))
        let barChildrenReads = OSAllocatedUnfairLock(initialState: 0)
        let pressed = OSAllocatedUnfairLock(initialState: [[AXElement]]())
        let unreadChildrenLogs = OSAllocatedUnfairLock(initialState: 0)

        func press(
            barChildren: AXReadResult<[AXElement]>? = nil,
            siblingPID: AXReadResult<pid_t> = .value(StrictBarReadTests.otherPID),
            targetChildren: AXReadResult<[AXElement]> = .absent,
            targetTitle: String = "Battery"
        ) async -> PressDispatchOutcome {
            let world = self
            let hooks = Executor.TestHooks(
                labelReader: StrictBarReadTests.labelReader(titled: target, title: targetTitle),
                pressResolved: { candidates, _, _, _ in
                    let elements = candidates.map(AXElement.init)
                    world.pressed.withLock { $0.append(elements) }
                    return .pressed
                },
                barReader: Executor.BarReader(
                    extrasBar: { _, _ in nil },
                    hostedBar: { _ in world.bar.raw },
                    children: { element in
                        if CFEqual(element, world.bar.raw) {
                            world.barChildrenReads.withLock { $0 += 1 }
                            return StrictBarReadTests.raw(barChildren ?? .value([world.target, world.sibling]))
                        }
                        return CFEqual(element, world.target.raw) ? StrictBarReadTests.raw(targetChildren) : .absent
                    },
                    pid: { element in
                        CFEqual(element, world.sibling.raw) ? siblingPID : .value(StrictBarReadTests.hostedPID)
                    }
                ),
                loggedUnreadHostedChildren: { world.unreadChildrenLogs.withLock { $0 += 1 } }
            )
            let match = StrictBarReadTests.match(
                bundle: "com.example.hosted",
                title: "Battery",
                windowID: 562,
                pid: StrictBarReadTests.hostedPID
            )
            return await Executor.$testHooks.withValue(hooks) {
                await Executor.pressHostedItem(
                    sourcePID: StrictBarReadTests.hostedPID,
                    match: match,
                    authorization: .unconstrained()
                )
            }
        }
    }

    @Test("A hosted bar's children or child PID read error ends as not dispatched, through the strict reads")
    func hostedBarReadErrorsFailClosed() async {
        let world = HostedBar()
        #expect(await world.press() == .delivered(reactionObserved: false), "control: the reader drives the live path")
        #expect(world.pressed.withLock { $0 } == [[world.target]])

        world.barChildrenReads.withLock { $0 = 0 }
        #expect(await world.press(barChildren: .error(.cannotComplete)) == .notDispatched)
        #expect(world.barChildrenReads.withLock { $0 } == 1, "the hosted bar's children are read through the strict read")

        let siblingUnread = await world.press(siblingPID: .error(.invalidUIElement))
        #expect(siblingUnread == .notDispatched, "a child whose PID can't be read could be a second one of the source's")
        #expect(world.pressed.withLock { $0.count } == 1, "neither error presses")
    }

    @Test("A hosted child's own children read error presses the identified child alone and logs it")
    func hostedChildChildrenErrorPressesChild() async {
        let world = HostedBar()
        #expect(await world.press(targetChildren: .absent) == .delivered(reactionObserved: false))
        #expect(await world.press(targetChildren: .value([world.leaf])) == .delivered(reactionObserved: false))
        #expect(world.pressed.withLock { $0 } == [[world.target], [world.leaf, world.target]])
        #expect(world.unreadChildrenLogs.withLock { $0 } == 0, "children that read log nothing")

        let unread = await world.press(targetChildren: .error(.cannotComplete))
        #expect(unread == .delivered(reactionObserved: false), "the identified child still takes the press")
        #expect(world.pressed.withLock { $0.last } == [world.target], "the candidates are exactly the child")
        #expect(world.unreadChildrenLogs.withLock { $0 } == 1, "the unread children are logged")
    }

    @Test("A hosted child whose identity check refuses logs nothing for its unread children (#438)")
    func refusedHostedChildLogsNothing() async {
        let world = HostedBar()
        let unread = AXReadResult<[AXElement]>.error(.cannotComplete)
        // leaf answers the hosted PID too, so the app owns two items: not a unique child.
        let twoOwned = await world.press(barChildren: .value([world.target, world.leaf]), targetChildren: unread)
        #expect(twoOwned == .refused(.identityUnverified))
        #expect(world.unreadChildrenLogs.withLock { $0 } == 0, "two owned items: a refused press logs no unread children")
        let mismatch = await world.press(targetChildren: unread, targetTitle: "Wi-Fi")
        #expect(mismatch == .refused(.identityUnverified), "a label that contradicts the match")
        #expect(world.unreadChildrenLogs.withLock { $0 } == 0, "a label mismatch: a refused press logs no unread children")
        #expect(world.pressed.withLock { $0 }.isEmpty, "nothing is pressed")
    }
}
