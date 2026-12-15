//
//  AXStatusItemMatch+HitTestWalk.swift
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
    /// Walks up at most `maxHops` `AXParent` hops from a hit-tested leaf element to find a
    /// confirmed `AXMenuBarItem` (or direct child of `AXMenuBar`), reading its labels and
    /// same-owner live bar children with per-element timeouts and strict AX error refusal.
    /// Fails closed over any `HitTestTreeReader`; the press path passes `HitTestTreeReader.live()`.
    static func inspectHitTestNode<Node>(
        _ element: Node,
        reader: HitTestTreeReader<Node>,
        maxHops: Int = 4,
        messagingTimeout: Float? = AXPrimitives.defaultMessagingTimeout,
        deadline: ContinuousClock.Instant? = nil
    ) -> HitTestInspection {
        inspectHitTestNodeWithContainer(
            element,
            reader: reader,
            maxHops: maxHops,
            messagingTimeout: messagingTimeout,
            deadline: deadline
        ).inspection
    }

    static func inspectHitTestNodeWithContainer<Node>(
        _ element: Node,
        reader: HitTestTreeReader<Node>,
        maxHops: Int = 4,
        messagingTimeout: Float? = AXPrimitives.defaultMessagingTimeout,
        deadline: ContinuousClock.Instant? = nil
    ) -> (inspection: HitTestInspection, container: Node?) {
        let budget = WalkBudget(messagingTimeout: messagingTimeout, deadline: deadline, now: reader.now)
        guard !budget.isExpired else { return (.timedOutFailure, nil) }
        let locatedResult = locateStatusItemContainer(from: element, reader: reader, maxHops: maxHops, budget: budget)
        if let failure = locatedResult.failure { return (.failed(failure), nil) }
        guard let located = locatedResult.located else {
            return (
                HitTestInspection(
                    isConfirmedContainer: false,
                    containerLabels: AXRawElementLabels(),
                    leafLabels: nil,
                    barChildrenLabels: nil
                ),
                nil
            )
        }
        let inspection = buildConfirmedInspection(
            container: located.container,
            hitLeaf: element,
            enclosingBar: located.enclosingBar,
            reader: reader,
            budget: budget
        )
        return (inspection, inspection.hasFailure ? nil : located.container)
    }

    static func buildConfirmedInspection<Node>(
        container: Node,
        hitLeaf: Node,
        enclosingBar: Node?,
        reader: HitTestTreeReader<Node>,
        budget: WalkBudget
    ) -> HitTestInspection {
        let containerLabels: AXRawElementLabels
        switch readNodeLabels(container, reader: reader, budget: budget) {
        case let .labels(labels): containerLabels = labels
        case .timedOut: return .timedOutFailure
        case let .error(status): return .axErrorFailure(status)
        }
        let leafLabels: AXRawElementLabels?
        if reader.isEqual(container, hitLeaf) {
            leafLabels = nil
        } else {
            switch readNodeLabels(hitLeaf, reader: reader, budget: budget) {
            case let .labels(labels): leafLabels = labels
            case .timedOut: return .timedOutFailure
            case let .error(status): return .axErrorFailure(status)
            }
        }
        let barResult = readSameOwnerBarChildren(
            container: container,
            enclosingBar: enclosingBar,
            reader: reader,
            budget: budget
        )
        if let failure = barResult.failure { return .failed(failure) }
        guard !budget.isExpired else { return .timedOutFailure }
        return HitTestInspection(
            isConfirmedContainer: true,
            containerLabels: containerLabels,
            leafLabels: leafLabels,
            barChildrenLabels: barResult.labels,
            containerBarIndex: barResult.containerBarIndex,
            usedDetachedFallback: barResult.usedDetachedFallback,
            failure: nil
        )
    }

    static func readNodeLabels<Node>(
        _ node: Node,
        reader: HitTestTreeReader<Node>,
        budget: WalkBudget
    ) -> AXLabelReadOutcome {
        if let failure = budget.prepare(node, using: reader) {
            return switch failure {
            case .timedOut: .timedOut
            case let .axError(status): .error(status)
            }
        }
        guard let timeout = budget.remainingTimeout else { return .timedOut }
        let outcome = reader.extractLabels(node, timeout, budget.deadline)
        guard !budget.isExpired else { return .timedOut }
        return outcome
    }

    private enum LocateStep<Node> {
        case found(container: Node, enclosingBar: Node?)
        case advance(Node)
        case stop
        case failed(WalkFailure)
    }

    static func locateStatusItemContainer<Node>(
        from element: Node,
        reader: HitTestTreeReader<Node>,
        maxHops: Int,
        budget: WalkBudget
    ) -> (located: (container: Node, enclosingBar: Node?)?, failure: WalkFailure?) {
        var current = element
        for _ in 0 ..< maxHops {
            switch stepLocateContainer(from: current, reader: reader, budget: budget) {
            case let .found(container, enclosingBar): return ((container, enclosingBar), nil)
            case let .advance(next): current = next
            case .stop: return (nil, nil)
            case let .failed(failure): return (nil, failure)
            }
        }
        return (nil, budget.isExpired ? .timedOut : nil)
    }

    private static func stepLocateContainer<Node>(
        from current: Node,
        reader: HitTestTreeReader<Node>,
        budget: WalkBudget
    ) -> LocateStep<Node> {
        if let failure = budget.prepare(current, using: reader) { return .failed(failure) }
        let roleRead = reader.role(current)
        guard !budget.isExpired else { return .failed(.timedOut) }
        if case let .error(status) = roleRead { return .failed(.axError(status)) }
        if case let .value(role) = roleRead, role == kAXMenuBarItemRole {
            let parentBar = resolveParentBar(for: current, reader: reader, budget: budget)
            if let failure = parentBar.failure { return .failed(failure) }
            return .found(container: current, enclosingBar: parentBar.located?.enclosingBar)
        }
        return stepToParentBar(from: current, reader: reader, budget: budget)
    }

    private static func stepToParentBar<Node>(
        from current: Node,
        reader: HitTestTreeReader<Node>,
        budget: WalkBudget
    ) -> LocateStep<Node> {
        if let failure = budget.prepare(current, using: reader) { return .failed(failure) }
        let parentRead = reader.parent(current)
        guard !budget.isExpired else { return .failed(.timedOut) }
        guard case let .value(parent) = parentRead else {
            if case let .error(status) = parentRead { return .failed(.axError(status)) }
            return .stop
        }
        if let failure = budget.prepare(parent, using: reader) { return .failed(failure) }
        let parentRoleRead = reader.role(parent)
        guard !budget.isExpired else { return .failed(.timedOut) }
        if case let .error(status) = parentRoleRead { return .failed(.axError(status)) }
        if case let .value(role) = parentRoleRead, role == kAXMenuBarRole {
            return .found(container: current, enclosingBar: parent)
        }
        return .advance(parent)
    }

    static func resolveParentBar<Node>(
        for container: Node,
        reader: HitTestTreeReader<Node>,
        budget: WalkBudget
    ) -> (located: (container: Node, enclosingBar: Node?)?, failure: WalkFailure?) {
        if let failure = budget.prepare(container, using: reader) { return (nil, failure) }
        let parentRead = reader.parent(container)
        guard !budget.isExpired else { return (nil, .timedOut) }
        guard case let .value(parent) = parentRead else {
            if case let .error(status) = parentRead { return (nil, .axError(status)) }
            return ((container, nil), nil)
        }
        if let failure = budget.prepare(parent, using: reader) { return (nil, failure) }
        let parentRoleRead = reader.role(parent)
        guard !budget.isExpired else { return (nil, .timedOut) }
        if case let .error(status) = parentRoleRead { return (nil, .axError(status)) }
        if case let .value(role) = parentRoleRead, role == kAXMenuBarRole {
            return ((container, parent), nil)
        }
        return ((container, nil), nil)
    }

    static func readSameOwnerBarChildren<Node>(
        container: Node,
        enclosingBar: Node?,
        reader: HitTestTreeReader<Node>,
        budget: WalkBudget
    ) -> BarChildrenReadResult {
        let detached = enclosingBar == nil
        let ownerRead = readOwnerPID(of: container, detached: detached, reader: reader, budget: budget)
        guard case let .success(ownerPID) = ownerRead else {
            if case let .failure(result) = ownerRead { return result }
            return .unreadable(detached: detached)
        }
        let barRead = resolveBarNode(enclosingBar: enclosingBar, ownerPID: ownerPID, reader: reader, budget: budget)
        guard case let .success(bar) = barRead else {
            if case let .failure(result) = barRead { return result }
            return .unreadable(detached: detached)
        }
        if let failure = budget.prepare(bar, using: reader) { return .failed(failure, detached: detached) }
        let rawChildrenRead = reader.children(bar)
        guard !budget.isExpired else { return .failed(.timedOut, detached: detached) }
        switch rawChildrenRead {
        case let .value(rawChildren):
            return extractMatchingBarChildren(
                rawChildren, container: container, ownerPID: ownerPID, detached: detached, reader: reader, budget: budget
            )
        case .absent:
            return .unreadable(detached: detached)
        case let .error(status):
            return .failed(.axError(status), detached: detached)
        }
    }

    private enum ResolvedStep<Value> {
        case success(Value)
        case failure(BarChildrenReadResult)
    }

    private static func readOwnerPID<Node>(
        of container: Node,
        detached: Bool,
        reader: HitTestTreeReader<Node>,
        budget: WalkBudget
    ) -> ResolvedStep<pid_t> {
        if let failure = budget.prepare(container, using: reader) {
            return .failure(.failed(failure, detached: detached))
        }
        let pidRead = reader.pid(container)
        guard !budget.isExpired else { return .failure(.failed(.timedOut, detached: detached)) }
        switch pidRead {
        case let .value(pid) where pid > 0: return .success(pid)
        case .value, .absent: return .failure(.unreadable(detached: detached))
        case let .error(status): return .failure(.failed(.axError(status), detached: detached))
        }
    }

    private static func resolveBarNode<Node>(
        enclosingBar: Node?,
        ownerPID: pid_t,
        reader: HitTestTreeReader<Node>,
        budget: WalkBudget
    ) -> ResolvedStep<Node> {
        if let enclosingBar { return .success(enclosingBar) }
        let appElement = reader.applicationElement(ownerPID)
        if let failure = budget.prepare(appElement, using: reader) {
            return .failure(.failed(failure, detached: true))
        }
        let barRead = reader.extrasBar(appElement)
        guard !budget.isExpired else { return .failure(.failed(.timedOut, detached: true)) }
        switch barRead {
        case let .value(bar): return .success(bar)
        case .absent: return .failure(.unreadable(detached: true))
        case let .error(status): return .failure(.failed(.axError(status), detached: true))
        }
    }

    private static func extractMatchingBarChildren<Node>(
        _ rawChildren: [Node],
        container: Node,
        ownerPID: pid_t,
        detached: Bool,
        reader: HitTestTreeReader<Node>,
        budget: WalkBudget
    ) -> BarChildrenReadResult {
        let filtered = filterSameOwnerChildren(
            rawChildren, ownerPID: ownerPID, detached: detached, reader: reader, budget: budget
        )
        guard case let .success(sameOwner) = filtered else {
            if case let .failure(result) = filtered { return result }
            return .unreadable(detached: detached)
        }
        if sameOwner.isEmpty {
            return BarChildrenReadResult(labels: [], containerBarIndex: nil, usedDetachedFallback: detached, failure: nil)
        }
        let containerBarIndex = sameOwner.firstIndex { reader.isEqual($0, container) }
        var extracted: [AXRawElementLabels] = []
        extracted.reserveCapacity(sameOwner.count)
        for child in sameOwner {
            switch readNodeLabels(child, reader: reader, budget: budget) {
            case let .labels(labels): extracted.append(labels)
            case .timedOut: return .failed(.timedOut, detached: detached)
            case let .error(status): return .failed(.axError(status), detached: detached)
            }
        }
        return BarChildrenReadResult(
            labels: extracted,
            containerBarIndex: containerBarIndex,
            usedDetachedFallback: detached,
            failure: nil
        )
    }

    private static func filterSameOwnerChildren<Node>(
        _ rawChildren: [Node],
        ownerPID: pid_t,
        detached: Bool,
        reader: HitTestTreeReader<Node>,
        budget: WalkBudget
    ) -> ResolvedStep<[Node]> {
        var sameOwner: [Node] = []
        for child in rawChildren {
            if let failure = budget.prepare(child, using: reader) {
                return .failure(.failed(failure, detached: detached))
            }
            let childPIDRead = reader.pid(child)
            guard !budget.isExpired else { return .failure(.failed(.timedOut, detached: detached)) }
            switch childPIDRead {
            case let .value(childPID):
                if childPID == ownerPID { sameOwner.append(child) }
            case .absent:
                return .failure(.unreadable(detached: detached))
            case let .error(status):
                return .failure(.failed(.axError(status), detached: detached))
            }
        }
        return .success(sameOwner)
    }
}
