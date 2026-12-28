//
//  MenuBarItemDirectPresser.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3
//

import Cocoa
import MenuBarModel
import ThawAXCore

/// Opens a menu-bar item's menu without posting into the global HID event
/// stream.
///
/// Used for an item a press is expected to open, or when no click can be
/// sent: a click warps the cursor, which the user sees.
nonisolated enum MenuBarItemDirectPresser {
    /// Result of a direct AX hit-test press, keeping terminal refusals distinct
    /// from an ordinary miss so callers stop fallbacks on revocation or identity refusal.
    enum DirectPressOutcome: Sendable {
        case opened(ClickReactionVerifier.Reaction)
        /// The owner took the press, or may have, and showed nothing. Nothing may follow it.
        case unseen
        /// The press reached no owner, so a click may follow.
        case notOpened
        case refused(PressRefusalReason)
    }

    /// Result of revalidating an item's current hit-test point after waits, carrying
    /// fresh sibling flags observed during `ClickBoundsRead.currentMatch`.
    enum PressPointResolution: Equatable, Sendable {
        case point(CGPoint, hasKnownSiblings: Bool = false, hasDuplicateSiblingTitle: Bool = false)
        case unavailable
        case refused(PressRefusalReason)
    }

    private static let diagLog = DiagLog(category: "MenuBarItemDirectPresser")

    /// Confirmed status-item container and hit leaf captured during aim verification,
    /// carried into post-settle `CFEqual` continuity and synchronous in-tap verification.
    struct VerifiedAimElement: Equatable, Sendable {
        let hitElement: AXElement
        let containerElement: AXElement
        let ownerPID: pid_t
        /// Whether ownerPID ran the item's own app at the aim, so the event tap reuses the answer
        /// instead of asking `NSRunningApplication`.
        let ownerIsSameApp: Bool
        let observedExplicitIdentifier: String?
    }

    #if DEBUG
    /// Test hook bundle replacing live Accessibility trust, hit-testing, and raw element
    /// inspection while driving the real `AXStatusItemMatch.matchesHitTest` and
    /// (when `performPress` is nil) the real `performAuthorizedPress` commit path.
    struct DirectPressHooks: Sendable {
        var isTrusted: @Sendable () -> Bool
        var pressPoint: (@Sendable (MenuBarItem, Bool, Bool) async -> PressPointResolution)?
        var hitElement: @Sendable (CGPoint) -> (element: AXUIElement, pid: pid_t)?
        var inspectElement: (@Sendable (AXUIElement) -> AXStatusItemMatch.HitTestInspection)?
        /// Optional `HitTestTreeReader<AXUIElement>` injected into production aim inspection (when
        /// `inspectElement` is nil) and production `verifyContainerSynchronously` so tests run the
        /// real in-tap wiring without live AX IPC (Opus S2).
        var treeReader: (@Sendable () -> AXStatusItemMatch.HitTestTreeReader<AXUIElement>)?
        var performPress: (@Sendable (AXUIElement, pid_t, MenuBarItem, CGPoint, PressAuthorization) async -> DirectPressOutcome)?
        /// Stands in for the `NSRunningApplication` lookup behind `isSameApp`.
        var runningBundleIdentifier: (@Sendable (pid_t) -> String?)?

        init(
            isTrusted: @escaping @Sendable () -> Bool,
            pressPoint: (@Sendable (MenuBarItem, Bool, Bool) async -> PressPointResolution)? = nil,
            hitElement: @escaping @Sendable (CGPoint) -> (element: AXUIElement, pid: pid_t)?,
            inspectElement: (@Sendable (AXUIElement) -> AXStatusItemMatch.HitTestInspection)? = nil,
            treeReader: (@Sendable () -> AXStatusItemMatch.HitTestTreeReader<AXUIElement>)? = nil,
            performPress: (@Sendable (AXUIElement, pid_t, MenuBarItem, CGPoint, PressAuthorization) async -> DirectPressOutcome)? = nil,
            runningBundleIdentifier: (@Sendable (pid_t) -> String?)? = nil
        ) {
            self.isTrusted = isTrusted
            self.pressPoint = pressPoint
            self.hitElement = hitElement
            self.inspectElement = inspectElement
            self.treeReader = treeReader
            self.performPress = performPress
            self.runningBundleIdentifier = runningBundleIdentifier
        }
    }

    @TaskLocal static var testHooks: DirectPressHooks?
    #endif

    /// Presses item and reports what its owner was observed to do.
    ///
    /// Keeps blocking hit-tests and AX presses off the main actor for foreign PIDs,
    /// while routing own-process elements (`AXPrimitives.isOwnProcess`) to `@MainActor`
    /// because AppKit answers own-process AX synchronously and is not thread-safe off main.
    @concurrent
    static func press(
        item: MenuBarItem,
        hasKnownSiblings: Bool = false,
        hasDuplicateSiblingTitle: Bool = false,
        authorization: PressAuthorization
    ) async -> DirectPressOutcome {
        if let reason = authorization.refusalReason() { return .refused(reason) }
        guard isAccessibilityTrusted() else {
            diagLog.info("press: not trusted for accessibility")
            return .notOpened
        }
        let resolution = await resolvePressPoint(
            for: item,
            hasKnownSiblings: hasKnownSiblings,
            hasDuplicateSiblingTitle: hasDuplicateSiblingTitle
        )
        guard case let .point(point, observedSiblings, observedDuplicate) = resolution else {
            if case let .refused(reason) = resolution { return .refused(reason) }
            return authorization.refusalReason().map(DirectPressOutcome.refused) ?? .notOpened
        }
        if let reason = authorization.refusalReason() { return .refused(reason) }
        guard let hit = resolveHitElement(at: point) else {
            diagLog.info("press: no element at (\(Int(point.x)), \(Int(point.y)))")
            return .notOpened
        }
        let match = AXStatusItemMatch(
            item: item,
            hasKnownSiblings: hasKnownSiblings || observedSiblings,
            hasDuplicateSiblingTitle: hasDuplicateSiblingTitle || observedDuplicate
        )
        guard let verified = await verifyHitElement(
            hit.element, elementPID: hit.pid, at: point, for: item, match: match
        ) else {
            return .refused(.identityUnverified)
        }
        if let reason = authorization.refusalReason() { return .refused(reason) }
        #if DEBUG
        if let performOverride = testHooks?.performPress {
            return await performOverride(hit.element, verified.ownerPID, item, point, authorization)
        }
        #endif
        return await performAuthorizedPress(
            element: hit.element, elementPID: verified.ownerPID, item: item, point: point, authorization: authorization
        )
    }

    static func isAccessibilityTrusted() -> Bool {
        #if DEBUG
        if let hooks = testHooks { return hooks.isTrusted() }
        #endif
        return AXHelpers.isProcessTrusted()
    }

    private static func resolvePressPoint(
        for item: MenuBarItem,
        hasKnownSiblings: Bool,
        hasDuplicateSiblingTitle: Bool
    ) async -> PressPointResolution {
        #if DEBUG
        if let override = testHooks?.pressPoint {
            return await override(item, hasKnownSiblings, hasDuplicateSiblingTitle)
        }
        #endif
        return await resolveCurrentPressPoint(
            for: item,
            hasKnownSiblings: hasKnownSiblings,
            hasDuplicateSiblingTitle: hasDuplicateSiblingTitle
        )
    }

    static func resolveHitElement(
        at point: CGPoint,
        messagingTimeout: Float = AXPrimitives.defaultMessagingTimeout
    ) -> (element: AXUIElement, pid: pid_t)? {
        #if DEBUG
        if let hooks = testHooks {
            return hooks.hitElement(point)
        }
        #endif
        return AXHelpers.nativeElement(at: point, messagingTimeout: messagingTimeout).map { elem in
            var pid: pid_t = 0
            AXUIElementGetPid(elem, &pid)
            return (elem, pid)
        }
    }

    static func verifyHitElement(
        _ element: AXUIElement,
        elementPID: pid_t,
        at point: CGPoint,
        for item: MenuBarItem,
        match: AXStatusItemMatch
    ) async -> VerifiedAimElement? {
        let sameApp = isSameApp(elementPID: elementPID, as: item)
        guard isPressable(elementPID: elementPID, for: item.reactionPIDs, sameApp: sameApp) else {
            diagLog.info("press: the element at (\(Int(point.x)), \(Int(point.y))) belongs to pid \(elementPID), not \(item.logString)")
            return nil
        }
        let sendableElement = AXElement(element)
        let (inspection, locatedContainer) = await runHitTestInspection(sendableElement, elementPID: elementPID)
        if inspection.failure == .timedOut {
            diagLog.info("press: the walk from the hit element ran past its overall deadline; not pressing")
            return nil
        }
        guard inspection.failure == nil,
              inspection.isConfirmedContainer,
              match.matchesHitTest(inspection),
              let container = locatedContainer
        else {
            diagLog.info("press: element at (\(Int(point.x)), \(Int(point.y))) failed positive identity for the item")
            return nil
        }
        let observedID = AXStatusItemMatch.consistentExplicitIdentifier(
            in: inspection,
            namespace: match.namespace
        )
        return VerifiedAimElement(
            hitElement: sendableElement,
            containerElement: container,
            ownerPID: elementPID,
            ownerIsSameApp: sameApp,
            observedExplicitIdentifier: observedID
        )
    }

    private static func runHitTestInspection(
        _ element: AXElement,
        elementPID: pid_t
    ) async -> (AXStatusItemMatch.HitTestInspection, AXElement?) {
        let inspect: (@Sendable (AXUIElement) -> AXStatusItemMatch.HitTestInspection)?
        let readerProvider: (@Sendable () -> AXStatusItemMatch.HitTestTreeReader<AXUIElement>)?
        #if DEBUG
        let hasTestHooks = testHooks != nil
        inspect = testHooks?.inspectElement
        readerProvider = testHooks?.treeReader
        #else
        let hasTestHooks = false
        inspect = nil
        readerProvider = nil
        #endif
        let run: @Sendable () -> (AXStatusItemMatch.HitTestInspection, AXElement?) = {
            if let inspect {
                return (inspect(element.raw), element)
            }
            // Hooks without a tree reader fail closed rather than reach live AX.
            guard let reader = readerProvider?() ?? (hasTestHooks ? nil : AXStatusItemMatch.HitTestTreeReader<AXUIElement>.live()) else {
                return (.axErrorFailure(.cannotComplete), nil)
            }
            let result = AXStatusItemMatch.inspectHitTestNodeWithContainer(
                element.raw,
                reader: reader,
                messagingTimeout: AXPrimitives.defaultMessagingTimeout,
                deadline: reader.now() + aimWalkTimeout
            )
            return (result.inspection, result.container.map(AXElement.init))
        }
        return AXPrimitives.isOwnProcess(elementPID) ? await MainActor.run(body: run) : run()
    }
}

nonisolated extension MenuBarItemDirectPresser {
    private static func performAuthorizedPress(
        element: AXUIElement,
        elementPID: pid_t,
        item: MenuBarItem,
        point: CGPoint,
        authorization: PressAuthorization
    ) async -> DirectPressOutcome {
        let target = MenuBarItemPressTarget(element: element, ownerPID: item.ownerPID)
        let snapshot = ClickReactionVerifier.snapshot(for: item, alsoWatching: elementPID)
        let fallbackPoint = processTargetedFallbackPoint(for: item, at: point)
        let sendableElement = AXElement(element)
        let outcome: MenuBarItemPressOutcome = if AXPrimitives.isOwnProcess(elementPID) {
            await MainActor.run { performOwnProcessPress(sendableElement.raw, authorization: authorization) }
        } else {
            await MenuBarItemPresserProvider.current.press(
                target,
                at: fallbackPoint,
                mayCommit: { authorization.isStillAuthorized }
            )
        }
        if outcome.wasRefused {
            return .refused(authorization.refusalReason() ?? .authorizationRevoked)
        }
        guard outcome.didOpen else {
            diagLog.info("press: \(item.logString) did not open: \(outcome.diagnosticDescription)")
            guard outcome.wasDelivered else { return .notOpened }
            // The presser looks only for a menu or popover. Any other new window also shows that the press worked.
            let late = await ClickReactionVerifier.verify(against: snapshot, budget: ClickReactionVerifier.lateBudget)
            return late.didReact ? .opened(late) : .unseen
        }
        diagLog.info("press: \(item.logString) opened: \(outcome.diagnosticDescription)")
        return .opened(await ClickReactionVerifier.verify(against: snapshot))
    }

    @MainActor
    private static func performOwnProcessPress(
        _ element: AXUIElement,
        authorization: PressAuthorization
    ) -> MenuBarItemPressOutcome {
        switch AXPrimitives.press(
            element,
            action: kAXPressAction,
            messagingTimeout: AXItemPresser.messagingTimeout,
            mayCommit: { authorization.isStillAuthorized }
        ) {
        case .pressed:
            MenuBarItemPressOutcome(didOpen: true, diagnosticDescription: "own-process AXPress succeeded")
        case .notPressed:
            MenuBarItemPressOutcome(didOpen: false, diagnosticDescription: "own-process AXPress did not open")
        case .uncertain:
            MenuBarItemPressOutcome(didOpen: false, wasDelivered: true, diagnosticDescription: "own-process AXPress got no answer")
        case .refused:
            MenuBarItemPressOutcome(didOpen: false, wasRefused: true, diagnosticDescription: "own-process AXPress refused")
        }
    }

    /// Where the process-targeted record may be aimed, or nil to withhold
    /// that rung entirely.
    ///
    /// Only for MenuBarAgent's composited items (overflow chevron, Live
    /// Activities); elsewhere the synthetic click has understood semantics.
    /// Whether the agent honors such a record is still unmeasured.
    static func processTargetedFallbackPoint(
        for item: MenuBarItem,
        at point: CGPoint
    ) -> CGPoint? {
        item.owningApplication?.bundleIdentifier == SharedConstants.menuBarHostingBundleID ? point : nil
    }

    /// Whether an element of elementPID may be pressed for an item whose reaction can come from
    /// reactionPIDs, or whose app elementPID runs: a relaunched menu-bar-only app keeps stale PIDs.
    static func isPressable(elementPID: pid_t, for reactionPIDs: Set<pid_t>, sameApp: Bool = false) -> Bool {
        guard elementPID > 0 else { return false }
        return sameApp || reactionPIDs.contains { $0 > 0 && $0 == elementPID }
    }

    /// Whether elementPID runs the app the item is named for. MenuBarAgent hosts other apps'
    /// items, so its elements never count as the item's own app.
    static func isSameApp(elementPID: pid_t, as item: MenuBarItem) -> Bool {
        guard let bundleID = runningBundleIdentifier(of: elementPID),
              bundleID != SharedConstants.menuBarHostingBundleID
        else { return false }
        return bundleID == item.tag.namespace.description
    }

    /// Revalidates `item`'s current drawn frame after waits via `ClickBoundsRead` + `DrawnItemFrame`.
    /// Never aims at stale tile bounds, never re-aims to a sibling by PID, preserves freshly observed
    /// siblings, and returns `.refused(.identityUnverified)` when identity is ambiguous.
    static func resolveCurrentPressPoint(
        for item: MenuBarItem,
        hasKnownSiblings: Bool,
        hasDuplicateSiblingTitle: Bool
    ) async -> PressPointResolution {
        guard !hasDuplicateSiblingTitle else {
            diagLog.info("press: refusing the item because a sibling shares its canonical title")
            return .refused(.identityUnverified)
        }
        let fresh: ClickBoundsRead.FreshBoundsMatch
        do {
            fresh = try await ClickBoundsRead.currentMatch(
                for: item,
                hasKnownSiblings: hasKnownSiblings,
                hasDuplicateSiblingTitle: hasDuplicateSiblingTitle
            )
        } catch MenuBarItemManager.EventError.identityUnverified {
            diagLog.info("press: fresh identity check refused the item; not pressing")
            return .refused(.identityUnverified)
        } catch {
            diagLog.info("press: could not revalidate the item's current bounds; not pressing")
            return .unavailable
        }
        let mergedSiblings = hasKnownSiblings || fresh.observedHasSiblings
        let mergedDuplicate = hasDuplicateSiblingTitle || fresh.observedHasDuplicateTitle
        let displays = ClickBoundsRead.displays()
        if let rejection = ClickTargetCheck.rejection(
            for: fresh.bounds,
            barWidth: ClickTargetCheck.barWidth(for: fresh.bounds, displays: displays),
            displays: displays
        ) {
            diagLog.info("press: the item's frame is \(rejection.logToken); not pressing")
            return .unavailable
        }
        guard let aimed = await DrawnItemFrame.clickFrame(
            for: fresh.bounds,
            ownerPID: item.ownerPID,
            sourcePID: item.sourcePID,
            in: ClickBoundsRead.drawnBar(),
            displays: displays,
            hasKnownSiblings: mergedSiblings,
            hasDuplicateSiblingTitle: mergedDuplicate,
            siblingAXFrames: fresh.siblingAXFrames
        ) else {
            diagLog.info("press: the item's frame has no verified drawn seat; not pressing")
            return (mergedSiblings || mergedDuplicate) ? .refused(.identityUnverified) : .unavailable
        }
        return .point(aimed.center, hasKnownSiblings: mergedSiblings, hasDuplicateSiblingTitle: mergedDuplicate)
    }
}
