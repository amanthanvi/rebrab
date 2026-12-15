//
//  AXStatusItemMatch+InTapVerification.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import ApplicationServices
import CoreGraphics
import Foundation
import MenuBarModel
import ThawAXCore

nonisolated extension AXStatusItemMatch {
    /// Outcome of synchronous in-tap container verification under one absolute deadline.
    struct InTapVerificationResult: Equatable, Sendable {
        let verified: Bool
        let failure: WalkFailure?
        let inspection: HitTestInspection?

        static func failed(_ failure: WalkFailure) -> Self {
            Self(verified: false, failure: failure, inspection: .failed(failure))
        }

        static let unverified = Self(verified: false, failure: nil, inspection: nil)
    }

    private enum FrameFallbackStep {
        case rect(CGRect)
        case failure(InTapVerificationResult)
    }

    /// Verifies an already-aimed status-item container synchronously inside the mouse-down
    /// gate using ONLY per-element reads under ONE absolute deadline (R1, no system-wide
    /// `AXUIElementCopyElementAtPosition`). Every AX message re-arms the messaging timeout
    /// to the remaining deadline (declining below the 5 ms floor without rounding up and
    /// failing closed on setter errors).
    static func verifyContainerInTap<Node>(
        container: Node,
        hitLeaf: Node,
        expectedPoint: CGPoint,
        isExpectedPID: (pid_t) -> Bool,
        match: AXStatusItemMatch,
        reader: HitTestTreeReader<Node>,
        messagingTimeout: Float = 0.05,
        deadline: ContinuousClock.Instant
    ) -> InTapVerificationResult {
        let budget = WalkBudget(messagingTimeout: messagingTimeout, deadline: deadline, now: reader.now)
        guard !budget.isExpired else { return .failed(.timedOut) }
        if let pidFailure = verifyContainerPID(container, isExpectedPID: isExpectedPID, reader: reader, budget: budget) {
            return pidFailure
        }
        if let frameFailure = verifyContainerFrame(container, contains: expectedPoint, reader: reader, budget: budget) {
            return frameFailure
        }
        let barResult = verifyStillStatusItemContainer(container, reader: reader, budget: budget)
        if let failure = barResult.failure { return .failed(failure) }
        guard barResult.isConfirmed else { return .unverified }
        let inspection = buildConfirmedInspection(
            container: container,
            hitLeaf: hitLeaf,
            enclosingBar: barResult.enclosingBar,
            reader: reader,
            budget: budget
        )
        if let failure = inspection.failure {
            return InTapVerificationResult(verified: false, failure: failure, inspection: inspection)
        }
        guard !budget.isExpired else { return .failed(.timedOut) }
        return InTapVerificationResult(
            verified: match.matchesHitTest(inspection),
            failure: nil,
            inspection: inspection
        )
    }

    private static func verifyContainerPID<Node>(
        _ container: Node,
        isExpectedPID: (pid_t) -> Bool,
        reader: HitTestTreeReader<Node>,
        budget: WalkBudget
    ) -> InTapVerificationResult? {
        if let failure = budget.prepare(container, using: reader) { return .failed(failure) }
        let pidRead = reader.pid(container)
        guard !budget.isExpired else { return .failed(.timedOut) }
        switch pidRead {
        case let .value(pid):
            return isExpectedPID(pid) ? nil : .unverified
        case .absent:
            return .unverified
        case let .error(status):
            return .failed(.axError(status))
        }
    }

    private static func verifyContainerFrame<Node>(
        _ container: Node,
        contains point: CGPoint,
        reader: HitTestTreeReader<Node>,
        budget: WalkBudget
    ) -> InTapVerificationResult? {
        if let failure = budget.prepare(container, using: reader) { return .failed(failure) }
        let frameRead = reader.axFrame(container)
        guard !budget.isExpired else { return .failed(.timedOut) }
        let rect: CGRect
        switch frameRead {
        case let .value(value):
            rect = value
        case .absent:
            return .unverified
        case let .error(status):
            return .failed(.axError(status))
        case .unsupported:
            switch readFallbackFrame(of: container, reader: reader, budget: budget) {
            case let .rect(value): rect = value
            case let .failure(result): return result
            }
        }
        let containsX = rect.width > 0 && rect.minX <= point.x && point.x <= rect.maxX
        let containsY = rect.height > 0 && rect.minY <= point.y && point.y <= rect.maxY
        return (containsX && containsY) ? nil : .unverified
    }

    private static func readFallbackFrame<Node>(
        of container: Node,
        reader: HitTestTreeReader<Node>,
        budget: WalkBudget
    ) -> FrameFallbackStep {
        if let failure = budget.prepare(container, using: reader) { return .failure(.failed(failure)) }
        let posRead = reader.position(container)
        guard !budget.isExpired else { return .failure(.failed(.timedOut)) }
        let origin: CGPoint
        switch posRead {
        case let .value(point): origin = point
        case .absent: return .failure(.unverified)
        case let .error(status): return .failure(.failed(.axError(status)))
        }
        if let failure = budget.prepare(container, using: reader) { return .failure(.failed(failure)) }
        let sizeRead = reader.size(container)
        guard !budget.isExpired else { return .failure(.failed(.timedOut)) }
        switch sizeRead {
        case let .value(size): return .rect(CGRect(origin: origin, size: size))
        case .absent: return .failure(.unverified)
        case let .error(status): return .failure(.failed(.axError(status)))
        }
    }

    private static func verifyStillStatusItemContainer<Node>(
        _ container: Node,
        reader: HitTestTreeReader<Node>,
        budget: WalkBudget
    ) -> (isConfirmed: Bool, enclosingBar: Node?, failure: WalkFailure?) {
        if let failure = budget.prepare(container, using: reader) { return (false, nil, failure) }
        let roleRead = reader.role(container)
        guard !budget.isExpired else { return (false, nil, .timedOut) }
        switch roleRead {
        case let .value(role) where role == kAXMenuBarItemRole:
            let parentBar = resolveParentBar(for: container, reader: reader, budget: budget)
            if let failure = parentBar.failure { return (false, nil, failure) }
            return (true, parentBar.located?.enclosingBar, nil)
        case .value, .absent:
            let parentBar = resolveParentBar(for: container, reader: reader, budget: budget)
            if let failure = parentBar.failure { return (false, nil, failure) }
            guard let enclosingBar = parentBar.located?.enclosingBar else {
                return (false, nil, nil)
            }
            return (true, enclosingBar, nil)
        case let .error(status):
            return (false, nil, .axError(status))
        }
    }
}
