//
//  AXStatusItemMatch+HitTestTypes.swift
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
    /// Fail-closed reason an AX hit-test walk or in-tap verification refused to trust a read.
    enum WalkFailure: Equatable, Sendable {
        case timedOut
        case axError(AXError)
    }

    /// Snapshot of a hit-tested AX element's container status, labels, enclosing bar children,
    /// container membership index (`CFEqual`), detached fallback status, and failure status.
    struct HitTestInspection: Equatable, Sendable {
        let isConfirmedContainer: Bool
        let containerLabels: AXRawElementLabels
        let leafLabels: AXRawElementLabels?
        let barChildrenLabels: [AXRawElementLabels]?
        let containerBarIndex: Int?
        let usedDetachedFallback: Bool
        let failure: WalkFailure?

        var timedOut: Bool { failure == .timedOut }
        var hasFailure: Bool { failure != nil }

        init(
            isConfirmedContainer: Bool,
            containerLabels: AXRawElementLabels,
            leafLabels: AXRawElementLabels?,
            barChildrenLabels: [AXRawElementLabels]?,
            containerBarIndex: Int? = nil,
            usedDetachedFallback: Bool = false,
            failure: WalkFailure? = nil
        ) {
            self.isConfirmedContainer = isConfirmedContainer
            self.containerLabels = containerLabels
            self.leafLabels = leafLabels
            self.barChildrenLabels = barChildrenLabels
            self.containerBarIndex = containerBarIndex
            self.usedDetachedFallback = usedDetachedFallback
            self.failure = failure
        }

        static let timedOutFailure = HitTestInspection(
            isConfirmedContainer: false,
            containerLabels: AXRawElementLabels(),
            leafLabels: nil,
            barChildrenLabels: nil,
            containerBarIndex: nil,
            usedDetachedFallback: false,
            failure: .timedOut
        )

        static func axErrorFailure(_ status: AXError) -> HitTestInspection {
            HitTestInspection(
                isConfirmedContainer: false,
                containerLabels: AXRawElementLabels(),
                leafLabels: nil,
                barChildrenLabels: nil,
                containerBarIndex: nil,
                usedDetachedFallback: false,
                failure: .axError(status)
            )
        }

        static func failed(_ failure: WalkFailure) -> HitTestInspection {
            switch failure {
            case .timedOut: .timedOutFailure
            case let .axError(status): .axErrorFailure(status)
            }
        }
    }

    /// Tree-reading primitives shared by async hit-test inspection and synchronous in-tap
    /// container verification, keeping every AX message individual and bounded by one deadline.
    struct HitTestTreeReader<Node> {
        let isEqual: (Node, Node) -> Bool
        let role: (Node) -> AXReadResult<String>
        let parent: (Node) -> AXReadResult<Node>
        let pid: (Node) -> AXReadResult<pid_t>
        let children: (Node) -> AXReadResult<[Node]>
        let axFrame: (Node) -> AXFrameReadResult
        let position: (Node) -> AXReadResult<CGPoint>
        let size: (Node) -> AXReadResult<CGSize>
        let applicationElement: (pid_t) -> Node
        let extrasBar: (Node) -> AXReadResult<Node>
        let extractLabels: (Node, Float?, ContinuousClock.Instant?) -> AXLabelReadOutcome
        let setMessagingTimeout: (Node, Float) -> AXError
        let now: () -> ContinuousClock.Instant

        static func live(now: @escaping () -> ContinuousClock.Instant = { .now }) -> HitTestTreeReader<AXUIElement> {
            HitTestTreeReader<AXUIElement>(
                isEqual: { CFEqual($0, $1) },
                role: { AXPrimitives.roleResult(of: $0) },
                parent: { AXPrimitives.parentResult(of: $0) },
                pid: { AXPrimitives.pidResult(of: $0) },
                children: { AXPrimitives.childrenResult(of: $0) },
                axFrame: { AXPrimitives.axFrameAttributeResult(of: $0) },
                position: { AXPrimitives.positionAttributeResult(of: $0) },
                size: { AXPrimitives.sizeAttributeResult(of: $0) },
                applicationElement: { AXUIElementCreateApplication($0) },
                extrasBar: { AXPrimitives.extrasMenuBarAttributeResult(of: $0) },
                extractLabels: { element, timeout, deadline in
                    AXRawElementLabels.extractStrict(
                        from: element,
                        stableIdentifier: MenuBarItemAXProvider.stableAXIdentifier,
                        messagingTimeout: timeout,
                        deadline: deadline,
                        now: now
                    )
                },
                setMessagingTimeout: { AXUIElementSetMessagingTimeout($0, $1) },
                now: now
            )
        }
    }

    struct WalkBudget {
        let messagingTimeout: Float?
        let deadline: ContinuousClock.Instant?
        let now: () -> ContinuousClock.Instant

        var isExpired: Bool {
            deadline.map { now() >= $0 } ?? false
        }

        /// Remaining per-element messaging timeout clamped to the one absolute deadline,
        /// returning `nil` when expired or below `AXPrimitives.minimumElementMessagingTimeout`
        /// (never rounding up past the deadline).
        var remainingTimeout: Float? {
            guard let deadline else { return messagingTimeout ?? AXPrimitives.defaultMessagingTimeout }
            let remaining = now().duration(to: deadline)
            return AXPrimitives.boundedMessagingTimeout(remaining: remaining, cap: messagingTimeout)
        }

        /// Re-arms `node`'s messaging timeout to the remaining deadline before one AX message,
        /// failing closed on expiry, below-floor remainder, or setter error.
        func prepare<Node>(_ node: Node, using reader: HitTestTreeReader<Node>) -> WalkFailure? {
            guard !isExpired, let timeout = remainingTimeout else { return .timedOut }
            let status = reader.setMessagingTimeout(node, timeout)
            guard status == .success else { return .axError(status) }
            return isExpired ? .timedOut : nil
        }
    }

    struct BarChildrenReadResult {
        let labels: [AXRawElementLabels]?
        let containerBarIndex: Int?
        let usedDetachedFallback: Bool
        let failure: WalkFailure?

        static func failed(_ failure: WalkFailure, detached: Bool) -> Self {
            Self(labels: nil, containerBarIndex: nil, usedDetachedFallback: detached, failure: failure)
        }

        static func unreadable(detached: Bool) -> Self {
            Self(labels: nil, containerBarIndex: nil, usedDetachedFallback: detached, failure: nil)
        }
    }
}
