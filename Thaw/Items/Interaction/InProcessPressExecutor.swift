//
//  InProcessPressExecutor.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ThawAXCore

#if DEBUG
nonisolated struct InProcessPressBarChild: @unchecked Sendable {
    let element: AXUIElement
    let pid: pid_t
    let labels: AXRawElementLabels
    let candidates: [AXUIElement]
}
#endif

/// Bounded, revocation-aware in-process executor for protected AX status-item presses.
///
/// Bypasses `ThawAXHelper`'s un-cancelable FIFO press lane so authorization is checked
/// both when acquiring the execution slot and immediately before `AXUIElementPerformAction`.
///
/// - Foreign PIDs run on a single dedicated serial `DispatchQueue` (strictly bounded to one
///   thread, keeping blocking AX IPC off both `@MainActor` and Swift's cooperative pool).
/// - Own-process PIDs (`AXPrimitives.isOwnProcess(pid)`) run on `@MainActor` because AppKit
///   answers own-process AX synchronously and is not thread-safe off the main thread.
nonisolated enum InProcessPressExecutor {
    #if DEBUG
    /// Test-only seams for reading fake extras/hosted AX bars and intercepting leaf AX presses
    /// so unit tests exercise the live `pressStatusItem`, `pressHostedItem`, and
    /// `pressHostedItemByProcess` `mayCommit` closures without live AX IPC.
    struct TestHooks: Sendable {
        var extrasBarChildren: (@Sendable (pid_t) -> [InProcessPressBarChild]?)?
        var hostedBarChildren: (@Sendable () -> [InProcessPressBarChild]?)?
        var labelReader: (@Sendable () -> AXLabelReader)?
        var pressElement: (@Sendable (AXUIElement, String, Float, () -> Bool) -> AXPrimitives.AXPressCommitResult)?
        var pressResolved: (@Sendable ([AXUIElement], String, Float, () -> Bool) -> AXPrimitives.AXPressCommitResult)?
        var processMatchesBundle: (@Sendable (pid_t, String) -> Bool)?
        /// Stands in for the live paths' AX reads (with `extrasBarChildren` and
        /// `hostedBarChildren` nil), so tests run the live paths' strict reads.
        var barReader: BarReader?
        /// Called beside the debug line logged when a hosted child's own children can't be read.
        var loggedUnreadHostedChildren: (@Sendable () -> Void)?
    }

    @TaskLocal static var testHooks: TestHooks?
    /// Test-only callback invoked immediately after `pressQueue.async` submits a foreign press task.
    @TaskLocal static var onEnqueuedForTesting: (@Sendable () -> Void)?
    #endif

    private static let pressQueue = DispatchQueue(
        label: "com.amanthanvi.rebrab.ax-press",
        qos: .userInteractive
    )

    /// Runs `work` on the appropriate thread for `pid`, refusing before queueing and again
    /// immediately after acquiring the execution slot if `authorization` was revoked.
    static func run<Result: Sendable>(
        forPID pid: pid_t,
        authorization: PressAuthorization,
        work: @escaping @Sendable () -> Result,
        onRefused: @escaping @Sendable (PressRefusalReason) -> Result
    ) async -> Result {
        if let reason = authorization.refusalReason() { return onRefused(reason) }
        if AXPrimitives.isOwnProcess(pid) {
            return await MainActor.run {
                if let reason = authorization.refusalReason() { return onRefused(reason) }
                return work()
            }
        }
        return await withCheckedContinuation { continuation in
            pressQueue.async {
                if let reason = authorization.refusalReason() {
                    continuation.resume(returning: onRefused(reason))
                    return
                }
                continuation.resume(returning: work())
            }
            #if DEBUG
            Self.onEnqueuedForTesting?()
            #endif
        }
    }

    /// Two-phase own-app AX status-item press (`kAXPressAction` or `kAXShowMenuAction`):
    /// Phase 1 resolves the unique positive-identity element; Phase 2 checks `authorization`
    /// immediately before `AXUIElementPerformAction`.
    static func pressStatusItem(
        pid: pid_t,
        match: AXStatusItemMatch,
        action: String,
        authorization: PressAuthorization,
        messagingTimeout: Float = AXPrimitives.defaultMessagingTimeout
    ) async -> PressDispatchOutcome {
        let context = captureCommitContext()
        return await run(
            forPID: pid,
            authorization: authorization,
            work: {
                autoreleasepool {
                    switch Self.readExtrasBarEntries(pid: pid, messagingTimeout: messagingTimeout, context: context) {
                    case .unavailable:
                        return .notDispatched
                    case let .refused(reason):
                        return .refused(reason)
                    case let .entries(elements, labels):
                        switch match.selectUniqueIndex(in: labels) {
                        case .notFound:
                            return labels.isEmpty ? .notDispatched : .refused(.identityUnverified)
                        case .ambiguous:
                            return .refused(.identityUnverified)
                        case let .matched(index):
                            let result = context.pressElement(
                                elements[index],
                                action: action,
                                timeout: messagingTimeout,
                                mayCommit: { authorization.isStillAuthorized }
                            )
                            return mapCommitResult(result, authorization: authorization)
                        }
                    }
                }
            },
            onRefused: { .refused($0) }
        )
    }

    /// Two-phase item-scoped MenuBarAgent hosted press: requires a unique MenuBarAgent
    /// child owned by `sourcePID` whose labels do not contradict `match`, then checks
    /// `authorization` immediately before `AXUIElementPerformAction`.
    static func pressHostedItem(
        sourcePID: pid_t,
        match: AXStatusItemMatch,
        authorization: PressAuthorization,
        messagingTimeout: Float = AXPrimitives.defaultMessagingTimeout
    ) async -> PressDispatchOutcome {
        let context = captureCommitContext()
        return await run(
            forPID: sourcePID,
            authorization: authorization,
            work: {
                autoreleasepool {
                    let resolved: (count: Int, labels: AXRawElementLabels, candidates: [AXUIElement], childrenUnread: Bool)
                    switch Self.resolveHostedChild(
                        sourcePID: sourcePID,
                        messagingTimeout: messagingTimeout,
                        context: context
                    ) {
                    case .unavailable:
                        return .notDispatched
                    case let .refused(reason):
                        return .refused(reason)
                    case let .resolved(count, labels, candidates, childrenUnread):
                        resolved = (count, labels, candidates, childrenUnread)
                    }
                    if let refusal = verifyHostedChild(
                        matchingChildrenCount: resolved.count,
                        labels: resolved.labels,
                        match: match
                    ) {
                        return .refused(refusal)
                    }
                    // Logged only once the child's identity checks out: a refused press presses no child (#438).
                    if resolved.childrenUnread { Self.logUnreadHostedChildren(context) }
                    let result = context.pressResolved(
                        resolved.candidates,
                        kAXPressAction,
                        messagingTimeout,
                        { authorization.isStillAuthorized }
                    )
                    return mapCommitResult(result, authorization: authorization)
                }
            },
            onRefused: { .refused($0) }
        )
    }

    /// Positive-identity gate for a MenuBarAgent hosted child before pressing:
    /// requires a unique child for `sourcePID`, no known siblings or duplicate titles,
    /// and a matching label for named targets (accepting wholly unlabeled children only
    /// for single-item generic or volatile targets).
    static func verifyHostedChild(
        matchingChildrenCount: Int,
        labels: AXRawElementLabels,
        match: AXStatusItemMatch
    ) -> PressRefusalReason? {
        guard matchingChildrenCount == 1 else { return .identityUnverified }
        if match.hasKnownSiblings || match.hasDuplicateSiblingTitle { return .identityUnverified }
        let hasPublishedLabel = labels.identifier != nil
            || labels.childIdentifier != nil
            || labels.accessibilityDescription != nil
            || labels.childDescription != nil
            || labels.title != nil
        if hasPublishedLabel {
            return match.matchesElement(rawLabels: labels, siblingCount: 1) ? nil : .identityUnverified
        }
        return (match.isGenericItem || match.isVolatileTitleOwner) ? nil : .identityUnverified
    }

    /// Explicitly process-scoped hosted press for lock-free `rebrab://proxy-press?bundle=X`.
    /// Checks `authorization` (`.processOnly`) and target process liveness/bundle match on queue
    /// entry and immediately before each `AXUIElementPerformAction`.
    static func pressHostedItemByProcess(
        sourcePID: pid_t,
        authorization: PressAuthorization,
        messagingTimeout: Float = AXPrimitives.defaultMessagingTimeout
    ) async -> PressDispatchOutcome {
        let context = captureCommitContext()
        return await run(
            forPID: sourcePID,
            authorization: authorization,
            work: {
                autoreleasepool {
                    if case let .processOnly(bundle) = authorization.scope,
                       !context.matchesBundle(sourcePID, bundle)
                    {
                        return .refused(.identityUnverified)
                    }
                    guard let candidateLists = Self.resolveHostedCandidateLists(
                        sourcePID: sourcePID,
                        messagingTimeout: messagingTimeout,
                        context: context
                    ) else {
                        return .notDispatched
                    }
                    for list in candidateLists {
                        // Logged for a list the press reaches only: the lists are read before the loop (#438).
                        if list.childrenUnread { Self.logUnreadHostedChildren(context) }
                        let result = context.pressResolved(list.candidates, kAXPressAction, messagingTimeout) {
                            guard authorization.isStillAuthorized else { return false }
                            if case let .processOnly(bundle) = authorization.scope {
                                return context.matchesBundle(sourcePID, bundle)
                            }
                            return true
                        }
                        if result != .notPressed {
                            return mapCommitResult(result, authorization: authorization)
                        }
                    }
                    return .notDispatched
                }
            },
            onRefused: { .refused($0) }
        )
    }

    private static func mapCommitResult(
        _ result: AXPrimitives.AXPressCommitResult,
        authorization: PressAuthorization
    ) -> PressDispatchOutcome {
        switch result {
        case .pressed: .delivered(reactionObserved: false)
        case .notPressed: .notDispatched
        case .uncertain: .uncertain
        case .refused: .refused(authorization.refusalReason() ?? .authorizationRevoked)
        }
    }
}

nonisolated extension InProcessPressExecutor {
    nonisolated struct CommitContext: Sendable {
        #if DEBUG
        let hooks: TestHooks?
        #endif

        func pressElement(
            _ element: AXUIElement,
            action: String,
            timeout: Float,
            mayCommit: () -> Bool
        ) -> AXPrimitives.AXPressCommitResult {
            #if DEBUG
            if let override = hooks?.pressElement { return override(element, action, timeout, mayCommit) }
            #endif
            return AXPrimitives.press(element, action: action, messagingTimeout: timeout, mayCommit: mayCommit)
        }

        func pressResolved(
            _ candidates: [AXUIElement],
            _ action: String,
            _ timeout: Float,
            _ mayCommit: () -> Bool
        ) -> AXPrimitives.AXPressCommitResult {
            #if DEBUG
            if let override = hooks?.pressResolved { return override(candidates, action, timeout, mayCommit) }
            #endif
            return AXPrimitives.pressResolvedElements(candidates, action: action, messagingTimeout: timeout, mayCommit: mayCommit)
        }

        var barReader: BarReader {
            #if DEBUG
            hooks?.barReader ?? .live
            #else
            .live
            #endif
        }

        func extractLabels(_ element: AXUIElement, timeout: Float) -> AXLabelReadOutcome {
            let reader: AXLabelReader
            #if DEBUG
            reader = hooks?.labelReader?() ?? .live
            #else
            reader = .live
            #endif
            return AXRawElementLabels.extractStrict(
                from: element,
                stableIdentifier: MenuBarItemAXProvider.stableAXIdentifier,
                messagingTimeout: timeout,
                deadline: nil,
                reader: reader
            )
        }

        func matchesBundle(_ pid: pid_t, _ expectedBundle: String) -> Bool {
            #if DEBUG
            if let override = hooks?.processMatchesBundle { return override(pid, expectedBundle) }
            #endif
            guard pid > 0, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
                return false
            }
            return expectedBundle.isEmpty || app.bundleIdentifier == expectedBundle
        }
    }

    static func captureCommitContext() -> CommitContext {
        #if DEBUG
        CommitContext(hooks: testHooks)
        #else
        CommitContext()
        #endif
    }
}
