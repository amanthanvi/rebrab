//
//  MenuBarItemDirectPresser+AimVerification.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import ApplicationServices
import CoreGraphics
import MenuBarModel
import ThawAXCore

nonisolated extension MenuBarItemDirectPresser {
    /// Absolute wall-clock ceiling for the complete synchronous in-tap container check (R1).
    static let inTapVerificationTimeout: Duration = .milliseconds(50)
    static let inTapElementMessagingTimeout: Float = 0.05
    /// Ceiling for one whole aim or post-settle walk, on top of each read's 0.25 s limit: an owner
    /// answering every read just inside that limit can't hold the press for the walk's full length.
    static let aimWalkTimeout: Duration = .seconds(1)

    #if DEBUG
    /// Test-only hook replacing `.live()` inside `verifyContainerSynchronously` so tests prove
    /// that setting `testHooks` without a `treeReader` fails closed before selecting live AX.
    @TaskLocal static var liveTreeReaderFactoryForTesting: (@Sendable () -> AXStatusItemMatch.HitTestTreeReader<AXUIElement>)?
    #endif

    /// Live AX hit-test and positive-identity verification at `point` (the AX-space real drawn copy)
    /// in the aim phase before spending click budget or warping the pointer.
    ///
    /// Checks Accessibility trust outside the tap and runs `AXUIElementCopyElementAtPosition`
    /// under the launch-time 0.25 s system-wide timeout (R1), requiring a confirmed status-item
    /// container passing `matchesHitTest`; unanswered or unconfirmed hits refuse (R2).
    @concurrent
    static func verifyAimPoint(
        _ point: CGPoint,
        for item: MenuBarItem,
        match: AXStatusItemMatch
    ) async -> VerifiedAimElement? {
        guard isAccessibilityTrusted() else {
            return nil
        }
        guard let hit = resolveHitElement(at: point) else {
            return nil
        }
        return await verifyHitElement(
            hit.element,
            elementPID: hit.pid,
            at: point,
            for: item,
            match: match
        )
    }

    /// Post-settle hit-test and `CFEqual` identity continuity check against the container
    /// captured in the aim phase (R2), refusing same-PID substitution at identical `(X, Y)`.
    @concurrent
    static func verifyPostSettleAim(
        _ point: CGPoint,
        expected: VerifiedAimElement,
        for item: MenuBarItem,
        match: AXStatusItemMatch
    ) async -> VerifiedAimElement? {
        guard let current = await verifyAimPoint(point, for: item, match: match) else {
            return nil
        }
        guard CFEqual(current.containerElement.raw, expected.containerElement.raw) else {
            return nil
        }
        return current
    }

    /// Synchronous in-tap verification of the already-aimed container inside `makeEntryEventTap`
    /// right before posting synthetic mouse-down (R1, R2).
    ///
    /// Never calls system-wide `AXUIElementCopyElementAtPosition`, `AXIsProcessTrusted` or
    /// `NSRunningApplication`: whether the owner runs the item's app comes from the aim phase.
    /// Performs only per-element AX reads bounded by ONE absolute 50 ms deadline (re-armed
    /// before every AX message), verifying PID, X+Y frame containment, confirmed container
    /// status, `CFEqual` live bar membership, strict AX errors, and explicit-first labels.
    static func verifyContainerSynchronously(
        _ verified: VerifiedAimElement,
        at point: CGPoint,
        for item: MenuBarItem,
        match: AXStatusItemMatch
    ) -> Bool {
        let reader: AXStatusItemMatch.HitTestTreeReader<AXUIElement>
        #if DEBUG
        if let hooks = testHooks {
            guard let supplied = hooks.treeReader?() else { return false }
            reader = supplied
        } else {
            reader = liveTreeReaderFactoryForTesting?() ?? AXStatusItemMatch.HitTestTreeReader<AXUIElement>.live()
        }
        #else
        reader = AXStatusItemMatch.HitTestTreeReader<AXUIElement>.live()
        #endif
        let deadline = reader.now() + inTapVerificationTimeout
        let result = AXStatusItemMatch.verifyContainerInTap(
            container: verified.containerElement.raw,
            hitLeaf: verified.hitElement.raw,
            expectedPoint: point,
            isExpectedPID: { pid in
                isPressable(
                    elementPID: pid,
                    for: item.reactionPIDs,
                    sameApp: pid == verified.ownerPID && verified.ownerIsSameApp
                )
            },
            match: match,
            reader: reader,
            messagingTimeout: inTapElementMessagingTimeout,
            deadline: deadline
        )
        return result.verified
    }

    /// The bundle identifier of the app running pid. It asks `NSRunningApplication`, so it runs
    /// in the aim phase and never inside the event tap.
    static func runningBundleIdentifier(of pid: pid_t) -> String? {
        #if DEBUG
        if let lookup = testHooks?.runningBundleIdentifier { return lookup(pid) }
        #endif
        return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
    }
}
