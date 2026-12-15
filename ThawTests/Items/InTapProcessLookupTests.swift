//
//  InTapProcessLookupTests.swift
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

/// The aim phase asks once whether the hit element's process runs the item's own app (an
/// `NSRunningApplication` lookup); the event tap reuses that answer and makes no lookup.
@Suite("The event tap reuses the aim's same-app answer")
struct InTapProcessLookupTests {
    private typealias Presser = MenuBarItemDirectPresser

    /// The item's recorded PID: stale, as for a menu-bar-only app that relaunched.
    private static let stalePID: pid_t = 61_001
    /// The relaunched app's PID, which owns the drawn element.
    private static let relaunchedPID: pid_t = 61_002
    private static let bundle = "com.example.relaunched"
    private static let bounds = CGRect(x: 900, y: 0, width: 24, height: 24)

    private static let item = MenuBarItem(
        tag: MenuBarItemTag(namespace: .string(bundle), title: "Relaunched", windowID: 611, instanceIndex: 0),
        windowID: 611,
        ownerPID: stalePID,
        sourcePID: stalePID,
        bounds: bounds,
        title: "Relaunched",
        isOnScreen: true
    )

    private static var match: AXStatusItemMatch {
        AXStatusItemMatch(item: item, hasKnownSiblings: false)
    }

    /// One status item under one bar; every element reports `elementPID`.
    private static func treeReader(
        bar: AXElement,
        element: AXElement,
        elementPID: pid_t
    ) -> @Sendable () -> AXStatusItemMatch.HitTestTreeReader<AXUIElement> {
        {
            AXStatusItemMatch.HitTestTreeReader<AXUIElement>(
                isEqual: { CFEqual($0, $1) },
                role: { CFEqual($0, bar.raw) ? .value(kAXMenuBarRole) : .value(kAXMenuBarItemRole) },
                parent: { CFEqual($0, bar.raw) ? .absent : .value(bar.raw) },
                pid: { _ in .value(elementPID) },
                children: { CFEqual($0, bar.raw) ? .value([element.raw]) : .value([]) },
                axFrame: { _ in .value(bounds) },
                position: { _ in .value(bounds.origin) },
                size: { _ in .value(bounds.size) },
                applicationElement: { AXUIElementCreateApplication($0) },
                extrasBar: { _ in .value(bar.raw) },
                extractLabels: { node, _, _ in
                    .labels(CFEqual(node, bar.raw) ? AXRawElementLabels() : AXRawElementLabels(title: "Relaunched"))
                },
                setMessagingTimeout: { _, _ in .success },
                now: { .now }
            )
        }
    }

    private static func hooks(
        element: AXElement,
        reader: @escaping @Sendable () -> AXStatusItemMatch.HitTestTreeReader<AXUIElement>,
        lookups: OSAllocatedUnfairLock<[pid_t]>,
        answer: String?
    ) -> Presser.DirectPressHooks {
        Presser.DirectPressHooks(
            isTrusted: { true },
            hitElement: { _ in (element.raw, relaunchedPID) },
            treeReader: reader,
            runningBundleIdentifier: { pid in
                lookups.withLock { $0.append(pid) }
                return answer
            }
        )
    }

    @Test("The aim looks the owner up once and the tap passes the relaunched owner on that answer")
    func tapReusesAimAnswer() async throws {
        let bar = AXElement(AXUIElementCreateApplication(61_000))
        let element = AXElement(AXUIElementCreateApplication(Self.relaunchedPID))
        let lookups = OSAllocatedUnfairLock(initialState: [pid_t]())
        let hooks = Self.hooks(
            element: element,
            reader: Self.treeReader(bar: bar, element: element, elementPID: Self.relaunchedPID),
            lookups: lookups,
            answer: Self.bundle
        )
        let point = Self.bounds.center
        let aimed = await Presser.$testHooks.withValue(hooks) {
            await Presser.verifyAimPoint(point, for: Self.item, match: Self.match)
        }
        let verified = try #require(aimed, "a relaunched app's own element passes the aim")
        #expect(verified.ownerPID == Self.relaunchedPID)
        #expect(verified.ownerIsSameApp, "the aim records that the owner runs the item's app")
        #expect(lookups.withLock { $0 } == [Self.relaunchedPID], "the aim asks once, for the hit element's PID")

        let passed = Presser.$testHooks.withValue(hooks) {
            Presser.verifyContainerSynchronously(verified, at: point, for: Self.item, match: Self.match)
        }
        #expect(passed, "the tap passes the owner on the aim's answer")
        #expect(lookups.withLock { $0.count } == 1, "the tap makes no NSRunningApplication lookup")
    }

    @Test("An owner that isn't the item's app, or can't be looked up, still refuses, and the tap never asks", arguments: [
        nil, SharedConstants.menuBarHostingBundleID, "com.example.other",
    ])
    func failedLookupFailsClosed(answer: String?) async {
        let bar = AXElement(AXUIElementCreateApplication(61_000))
        let element = AXElement(AXUIElementCreateApplication(Self.relaunchedPID))
        let lookups = OSAllocatedUnfairLock(initialState: [pid_t]())
        let hooks = Self.hooks(
            element: element,
            reader: Self.treeReader(bar: bar, element: element, elementPID: Self.relaunchedPID),
            lookups: lookups,
            answer: answer
        )
        let point = Self.bounds.center
        let aimed = await Presser.$testHooks.withValue(hooks) {
            await Presser.verifyAimPoint(point, for: Self.item, match: Self.match)
        }
        #expect(aimed == nil, "the aim refuses an element outside the item's PIDs and app")
        #expect(lookups.withLock { $0 } == [Self.relaunchedPID])

        let notSameApp = Presser.VerifiedAimElement(
            hitElement: element,
            containerElement: element,
            ownerPID: Self.relaunchedPID,
            ownerIsSameApp: false,
            observedExplicitIdentifier: nil
        )
        lookups.withLock { $0 = [] }
        let passed = Presser.$testHooks.withValue(hooks) {
            Presser.verifyContainerSynchronously(notSameApp, at: point, for: Self.item, match: Self.match)
        }
        #expect(!passed, "the tap refuses an owner the aim didn't find to be the item's app")
        #expect(lookups.withLock { $0 }.isEmpty, "the tap makes no NSRunningApplication lookup")
    }

    @Test("The aim's answer covers only the aimed PID: a container in another process refuses")
    func answerCoversOnlyAimedPID() {
        let bar = AXElement(AXUIElementCreateApplication(61_000))
        let element = AXElement(AXUIElementCreateApplication(Self.relaunchedPID))
        let containerPID: pid_t = 61_003
        let lookups = OSAllocatedUnfairLock(initialState: [pid_t]())
        let hooks = Self.hooks(
            element: element,
            reader: Self.treeReader(bar: bar, element: element, elementPID: containerPID),
            lookups: lookups,
            answer: Self.bundle
        )
        let point = Self.bounds.center
        func tapPasses(aimedPID: pid_t) -> Bool {
            let verified = Presser.VerifiedAimElement(
                hitElement: element,
                containerElement: element,
                ownerPID: aimedPID,
                ownerIsSameApp: true,
                observedExplicitIdentifier: nil
            )
            return Presser.$testHooks.withValue(hooks) {
                Presser.verifyContainerSynchronously(verified, at: point, for: Self.item, match: Self.match)
            }
        }
        #expect(tapPasses(aimedPID: containerPID), "control: the answer holds for the PID it was found for")
        #expect(!tapPasses(aimedPID: Self.relaunchedPID), "a container in another process doesn't inherit the answer")
        #expect(lookups.withLock { $0 }.isEmpty, "the tap makes no NSRunningApplication lookup")
    }
}
