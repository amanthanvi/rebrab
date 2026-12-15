//
//  AXElementLabels.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import ApplicationServices
import Foundation

/// Injectable low-level AX label operations shared by lenient listing (`extract`)
/// and strict press verification (`extractStrict`).
public struct AXLabelReader {
    public var stringAttribute: (AXUIElement, String) -> AXReadResult<String>
    public var children: (AXUIElement) -> AXReadResult<[AXUIElement]>
    public var setMessagingTimeout: (AXUIElement, Float) -> AXError

    public init(
        stringAttribute: @escaping (AXUIElement, String) -> AXReadResult<String>,
        children: @escaping (AXUIElement) -> AXReadResult<[AXUIElement]>,
        setMessagingTimeout: @escaping (AXUIElement, Float) -> AXError
    ) {
        self.stringAttribute = stringAttribute
        self.children = children
        self.setMessagingTimeout = setMessagingTimeout
    }

    public static var live: AXLabelReader {
        AXLabelReader(
            stringAttribute: { AXPrimitives.stringAttributeResult($0, $1) },
            children: { AXPrimitives.childrenResult(of: $0) },
            setMessagingTimeout: { AXUIElementSetMessagingTimeout($0, $1) }
        )
    }
}

/// Raw accessibility strings read from one status-item element and, when needed,
/// one level down into its direct children. Shared by the helper walk and the
/// in-process press checks so both inspect the exact same attributes.
public struct AXRawElementLabels: Equatable, Sendable {
    public var identifier: String?
    public var childIdentifier: String?
    public var accessibilityDescription: String?
    public var childDescription: String?
    public var title: String?

    public init(
        identifier: String? = nil,
        childIdentifier: String? = nil,
        accessibilityDescription: String? = nil,
        childDescription: String? = nil,
        title: String? = nil
    ) {
        self.identifier = identifier
        self.childIdentifier = childIdentifier
        self.accessibilityDescription = accessibilityDescription
        self.childDescription = childDescription
        self.title = title
    }

    /// Lenient per-field label read for menu-bar listing: a failed or absent attribute
    /// nils only its own field so other attributes on the element remain intact.
    public static func extract(
        from element: AXUIElement,
        stableIdentifier: (String?) -> String? = { $0 },
        reader: AXLabelReader = .live
    ) -> AXRawElementLabels {
        let identifier = lenientString(reader.stringAttribute(element, kAXIdentifierAttribute))
        let accessibilityDescription = lenientString(reader.stringAttribute(element, kAXDescriptionAttribute))
        let title = lenientString(reader.stringAttribute(element, kAXTitleAttribute))

        var childIdentifier: String?
        var childDescription: String?
        if stableIdentifier(identifier) == nil || accessibilityDescription == nil,
           case let .value(childElements) = reader.children(element)
        {
            for child in childElements {
                if childIdentifier == nil {
                    let raw = lenientString(reader.stringAttribute(child, kAXIdentifierAttribute))
                    childIdentifier = stableIdentifier(raw)
                }
                if childDescription == nil {
                    childDescription = lenientString(reader.stringAttribute(child, kAXDescriptionAttribute))
                }
                if childIdentifier != nil, childDescription != nil {
                    break
                }
            }
        }
        return AXRawElementLabels(
            identifier: identifier,
            childIdentifier: childIdentifier,
            accessibilityDescription: accessibilityDescription,
            childDescription: childDescription,
            title: title
        )
    }

    /// Reads labels with strict separation between successful absence, AX communication/state
    /// errors, and deadline expiry, re-arming `setMessagingTimeout` to the remaining deadline
    /// before every AX IPC (never rounding up below the 5 ms floor; failing closed on setter error).
    public static func extractStrict(
        from element: AXUIElement,
        stableIdentifier: (String?) -> String? = { $0 },
        messagingTimeout: Float?,
        deadline: ContinuousClock.Instant?,
        now: @escaping () -> ContinuousClock.Instant = { .now },
        reader: AXLabelReader = .live
    ) -> AXLabelReadOutcome {
        let budget = LabelReadBudget(
            messagingTimeout: messagingTimeout,
            deadline: deadline,
            now: now,
            setMessagingTimeout: reader.setMessagingTimeout
        )
        let idRead = readString(element, kAXIdentifierAttribute, budget: budget, reader: reader)
        guard case let .ok(identifier) = idRead else { return idRead.asFailureOutcome }
        let descRead = readString(element, kAXDescriptionAttribute, budget: budget, reader: reader)
        guard case let .ok(accessibilityDescription) = descRead else { return descRead.asFailureOutcome }
        let titleRead = readString(element, kAXTitleAttribute, budget: budget, reader: reader)
        guard case let .ok(title) = titleRead else { return titleRead.asFailureOutcome }

        let needsChildren = stableIdentifier(identifier) == nil || accessibilityDescription == nil
        var childIdentifier: String?
        var childDescription: String?
        if needsChildren {
            switch readChildLabels(
                of: element,
                stableIdentifier: stableIdentifier,
                budget: budget,
                reader: reader
            ) {
            case let .ok(found):
                childIdentifier = found.identifier
                childDescription = found.description
            case .timedOut:
                return .timedOut
            case let .error(status):
                return .error(status)
            }
        }
        return .labels(
            AXRawElementLabels(
                identifier: identifier,
                childIdentifier: childIdentifier,
                accessibilityDescription: accessibilityDescription,
                childDescription: childDescription,
                title: title
            )
        )
    }

    private static func lenientString(_ result: AXReadResult<String>) -> String? {
        if case let .value(text) = result { return text }
        return nil
    }

    private struct LabelReadBudget {
        let messagingTimeout: Float?
        let deadline: ContinuousClock.Instant?
        let now: () -> ContinuousClock.Instant
        let setMessagingTimeout: (AXUIElement, Float) -> AXError

        var isExpired: Bool {
            deadline.map { now() >= $0 } ?? false
        }

        func apply(to node: AXUIElement) -> StepOutcome<Void> {
            let timeout: Float?
            if let deadline {
                let remaining = now().duration(to: deadline)
                guard let bounded = AXPrimitives.boundedMessagingTimeout(
                    remaining: remaining,
                    cap: messagingTimeout
                ) else {
                    return .timedOut
                }
                timeout = bounded
            } else {
                timeout = messagingTimeout
            }
            if let timeout {
                let status = setMessagingTimeout(node, timeout)
                guard status == .success else { return .error(status) }
            }
            return isExpired ? .timedOut : .ok(())
        }
    }

    private enum StepOutcome<Value> {
        case ok(Value)
        case timedOut
        case error(AXError)

        var asFailureOutcome: AXLabelReadOutcome {
            switch self {
            case .ok, .timedOut: .timedOut
            case let .error(status): .error(status)
            }
        }
    }

    private static func readString(
        _ element: AXUIElement,
        _ attribute: String,
        budget: LabelReadBudget,
        reader: AXLabelReader
    ) -> StepOutcome<String?> {
        switch budget.apply(to: element) {
        case .ok: break
        case .timedOut: return .timedOut
        case let .error(status): return .error(status)
        }
        let read = reader.stringAttribute(element, attribute)
        guard !budget.isExpired else { return .timedOut }
        switch read {
        case let .value(value): return .ok(value)
        case .absent: return .ok(nil)
        case let .error(status): return .error(status)
        }
    }

    private static func readChildLabels(
        of element: AXUIElement,
        stableIdentifier: (String?) -> String?,
        budget: LabelReadBudget,
        reader: AXLabelReader
    ) -> StepOutcome<(identifier: String?, description: String?)> {
        switch budget.apply(to: element) {
        case .ok: break
        case .timedOut: return .timedOut
        case let .error(status): return .error(status)
        }
        let childrenRead = reader.children(element)
        guard !budget.isExpired else { return .timedOut }
        let childElements: [AXUIElement]
        switch childrenRead {
        case let .value(children): childElements = children
        case .absent: return .ok((nil, nil))
        case let .error(status): return .error(status)
        }
        var childIdentifier: String?
        var childDescription: String?
        for child in childElements {
            if childIdentifier == nil {
                switch readString(child, kAXIdentifierAttribute, budget: budget, reader: reader) {
                case let .ok(rawID): childIdentifier = stableIdentifier(rawID)
                case .timedOut: return .timedOut
                case let .error(status): return .error(status)
                }
            }
            if childDescription == nil {
                switch readString(child, kAXDescriptionAttribute, budget: budget, reader: reader) {
                case let .ok(rawDesc): childDescription = rawDesc
                case .timedOut: return .timedOut
                case let .error(status): return .error(status)
                }
            }
            if childIdentifier != nil, childDescription != nil {
                break
            }
        }
        return .ok((childIdentifier, childDescription))
    }
}
