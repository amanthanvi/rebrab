//
//  AimWalkDeadlineTests.swift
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

/// The async aim walk and the post-settle walk each run under one overall deadline on top of
/// each read's 0.25 s limit, timed on the walk reader's own clock.
@Suite("The aim and post-settle walks stop at one overall deadline")
struct AimWalkDeadlineTests {
    private typealias Presser = MenuBarItemDirectPresser

    private static let pid: pid_t = 61_101
    private static let bounds = CGRect(x: 900, y: 0, width: 24, height: 24)
    /// Each slow read takes this long on the walk's clock: under the 0.25 s per-read limit.
    private static let slowRead: Duration = .milliseconds(240)

    private static let item = MenuBarItem(
        tag: MenuBarItemTag(namespace: .string("com.example.slow"), title: "Slow", windowID: 612, instanceIndex: 0),
        windowID: 612,
        ownerPID: pid,
        sourcePID: pid,
        bounds: bounds,
        title: "Slow",
        isOnScreen: true
    )

    /// The walk's clock: every AX read advances it by `step` and is counted.
    private final class VirtualClock: Sendable {
        private struct State {
            var now = ContinuousClock.now
            var step = Duration.zero
            var reads = 0
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        var now: ContinuousClock.Instant { state.withLock { $0.now } }
        var reads: Int { state.withLock { $0.reads } }

        func read() {
            state.withLock { state in
                state.reads += 1
                state.now += state.step
            }
        }

        func restart(step: Duration) {
            state.withLock { state in
                state.step = step
                state.reads = 0
            }
        }
    }

    private static func hooks(clock: VirtualClock) -> Presser.DirectPressHooks {
        let bar = AXElement(AXUIElementCreateApplication(61_100))
        let element = AXElement(AXUIElementCreateApplication(pid))
        return Presser.DirectPressHooks(
            isTrusted: { true },
            hitElement: { _ in (element.raw, pid) },
            treeReader: {
                AXStatusItemMatch.HitTestTreeReader<AXUIElement>(
                    isEqual: { CFEqual($0, $1) },
                    role: { node in
                        clock.read()
                        return CFEqual(node, bar.raw) ? .value(kAXMenuBarRole) : .value(kAXMenuBarItemRole)
                    },
                    parent: { node in
                        clock.read()
                        return CFEqual(node, bar.raw) ? .absent : .value(bar.raw)
                    },
                    pid: { _ in
                        clock.read()
                        return .value(pid)
                    },
                    children: { node in
                        clock.read()
                        return CFEqual(node, bar.raw) ? .value([element.raw]) : .value([])
                    },
                    axFrame: { _ in
                        clock.read()
                        return .value(bounds)
                    },
                    position: { _ in
                        clock.read()
                        return .value(bounds.origin)
                    },
                    size: { _ in
                        clock.read()
                        return .value(bounds.size)
                    },
                    applicationElement: { AXUIElementCreateApplication($0) },
                    extrasBar: { _ in
                        clock.read()
                        return .value(bar.raw)
                    },
                    extractLabels: { node, _, _ in
                        clock.read()
                        return .labels(CFEqual(node, bar.raw) ? AXRawElementLabels() : AXRawElementLabels(title: "Slow"))
                    },
                    setMessagingTimeout: { _, _ in .success },
                    now: { clock.now }
                )
            },
            runningBundleIdentifier: { _ in nil }
        )
    }

    @Test("A walk whose reads each stay under the per-read limit stops at the overall deadline and refuses")
    func slowWalkStopsAtDeadline() async throws {
        let clock = VirtualClock()
        let hooks = Self.hooks(clock: clock)
        let match = AXStatusItemMatch(item: Self.item, hasKnownSiblings: false)
        let point = Self.bounds.center
        let timeout = Presser.aimWalkTimeout

        // Control: an owner that answers at once passes, and the full walk takes this many reads.
        let answered = await Presser.$testHooks.withValue(hooks) {
            await Presser.verifyAimPoint(point, for: Self.item, match: match)
        }
        let expected = try #require(answered, "control: an answering owner passes the aim")
        let fullWalkReads = clock.reads
        #expect(Self.slowRead * fullWalkReads > timeout, "at 0.24 s a read the full walk outlasts the deadline")

        for walk in ["aim", "post-settle"] {
            clock.restart(step: Self.slowRead)
            let start = clock.now
            let result = await Presser.$testHooks.withValue(hooks) { () async -> Presser.VerifiedAimElement? in
                if walk == "aim" {
                    return await Presser.verifyAimPoint(point, for: Self.item, match: match)
                }
                return await Presser.verifyPostSettleAim(point, expected: expected, for: Self.item, match: match)
            }
            let elapsed = clock.now - start
            #expect(result == nil, "the \(walk) walk refuses once its deadline passes")
            #expect(clock.reads < fullWalkReads, "the \(walk) walk stops before finishing")
            #expect(elapsed >= timeout, "the \(walk) walk runs until its deadline")
            #expect(elapsed < timeout + Self.slowRead * 2, "the \(walk) walk stops at its deadline")
        }
    }
}
