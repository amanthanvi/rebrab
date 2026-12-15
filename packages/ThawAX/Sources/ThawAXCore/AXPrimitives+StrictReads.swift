//
//  AXPrimitives+StrictReads.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import ApplicationServices
import CoreGraphics
import Foundation

/// Outcome of one raw AX read, keeping AX error statuses distinct from a
/// successful absence or unsupported attribute so fail-closed verifiers never
/// treat communication, invalid-element, or timeout errors as benign absence.
public enum AXReadResult<Value> {
    case value(Value)
    case absent
    case error(AXError)
}

extension AXReadResult: Equatable where Value: Equatable {}
extension AXReadResult: Sendable where Value: Sendable {}

/// Outcome of reading a single `AXFrame` attribute, keeping `.attributeUnsupported`
/// distinct from `.noValue` so callers fall back to `AXPosition` + `AXSize` only
/// when `AXFrame` itself is unsupported.
public enum AXFrameReadResult: Equatable, Sendable {
    case value(CGRect)
    case unsupported
    case absent
    case error(AXError)
}

/// Outcome of reading an element's accessibility labels with strict error and
/// deadline reporting.
public enum AXLabelReadOutcome: Equatable, Sendable {
    case labels(AXRawElementLabels)
    case timedOut
    case error(AXError)
}

public extension AXPrimitives {
    /// Smallest per-element messaging duration (5 ms) honored by `AXUIElementSetMessagingTimeout`
    /// without approaching 0 (which resets to macOS's roughly 6-second default).
    static let minimumElementMessagingDuration: Duration = .milliseconds(5)

    /// Smallest per-element messaging timeout (5 ms) as `Float`. Any remaining deadline below
    /// `minimumElementMessagingDuration` is declined rather than rounded up past the deadline (R1).
    static let minimumElementMessagingTimeout: Float = 0.005

    /// Computes a per-element `Float` messaging timeout in seconds from an exact remaining
    /// `Duration` and optional `cap`, comparing the exact `Duration` against the 5 ms floor
    /// and stepping downward until the returned `Float` never exceeds the exact remaining `Duration`.
    static func boundedMessagingTimeout(remaining: Duration, cap: Float?) -> Float? {
        guard remaining >= minimumElementMessagingDuration else { return nil }
        let (seconds, attoseconds) = remaining.components
        var bounded = Float(Double(seconds) + Double(attoseconds) / 1e18)
        if let cap {
            bounded = min(cap, bounded)
        }
        while bounded >= minimumElementMessagingTimeout,
              !floatIsAtMostDuration(bounded, seconds: seconds, attoseconds: attoseconds) {
            bounded = bounded.nextDown
        }
        guard bounded >= minimumElementMessagingTimeout else { return nil }
        return bounded
    }

    /// Compares a finite Float at or above the messaging floor against the exact duration components.
    private static func floatIsAtMostDuration(_ value: Float, seconds: Int64, attoseconds: Int64) -> Bool {
        let whole = value.rounded(.down)
        guard let wholeSeconds = Int64(exactly: whole) else { return false }
        guard wholeSeconds == seconds else { return wholeSeconds < seconds }
        let fraction = value - whole
        guard fraction > 0 else { return true }
        // A nonzero fraction at this floor is a normal binary32 number. Restore its leading bit
        // and cross-multiply its power-of-two denominator against the attoseconds per second.
        let significand = UInt128(fraction.significandBitPattern | (1 << 23))
        let denominatorShift = 23 - fraction.exponent
        return significand * 1_000_000_000_000_000_000 <= UInt128(attoseconds) << denominatorShift
    }

    /// Sets the process-wide AX messaging timeout on the system-wide element once at launch
    /// so `AXUIElementCopyElementAtPosition` never falls back to macOS's roughly 6-second
    /// default and callers never mutate global timeout state per call.
    static func configureSystemWideMessagingTimeout(_ timeout: Float = defaultMessagingTimeout) {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, timeout)
    }

    /// Whether an `AXError` code represents a successful absence or unsupported attribute
    /// rather than an AX communication, permission, timeout, or invalid-element failure.
    static func isAttributeAbsenceStatus(_ status: AXError) -> Bool {
        status == .noValue || status == .attributeUnsupported
    }

    static func copyAttributeResult(_ element: AXUIElement, _ attribute: String) -> AXReadResult<CFTypeRef> {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        if status == .success {
            guard let value else { return .absent }
            return .value(value)
        }
        return isAttributeAbsenceStatus(status) ? .absent : .error(status)
    }

    static func stringAttributeResult(_ element: AXUIElement, _ attribute: String) -> AXReadResult<String> {
        switch copyAttributeResult(element, attribute) {
        case let .value(raw):
            guard let text = raw as? String else { return .error(.failure) }
            return text.isEmpty ? .absent : .value(text)
        case .absent:
            return .absent
        case let .error(status):
            return .error(status)
        }
    }

    static func elementAttributeResult(_ element: AXUIElement, _ attribute: String) -> AXReadResult<AXUIElement> {
        switch copyAttributeResult(element, attribute) {
        case let .value(raw):
            guard CFGetTypeID(raw) == AXUIElementGetTypeID() else { return .error(.failure) }
            return .value(unsafeDowncast(raw, to: AXUIElement.self))
        case .absent:
            return .absent
        case let .error(status):
            return .error(status)
        }
    }

    static func childrenResult(of element: AXUIElement) -> AXReadResult<[AXUIElement]> {
        switch copyAttributeResult(element, kAXChildrenAttribute) {
        case let .value(raw):
            guard let elements = raw as? [AXUIElement] else { return .error(.failure) }
            return .value(elements)
        case .absent:
            return .absent
        case let .error(status):
            return .error(status)
        }
    }

    static func pidResult(of element: AXUIElement) -> AXReadResult<pid_t> {
        var pid: pid_t = 0
        let status = AXUIElementGetPid(element, &pid)
        guard status == .success else { return .error(status) }
        return .value(pid)
    }

    static func parentResult(of element: AXUIElement) -> AXReadResult<AXUIElement> {
        elementAttributeResult(element, kAXParentAttribute as String)
    }

    static func roleResult(of element: AXUIElement) -> AXReadResult<String> {
        stringAttributeResult(element, kAXRoleAttribute as String)
    }

    /// Reads `AXExtrasMenuBar` from an already-created application element in one AX message,
    /// letting callers arm and re-verify a single deadline budget around the setter and read.
    static func extrasMenuBarAttributeResult(of appElement: AXUIElement) -> AXReadResult<AXUIElement> {
        elementAttributeResult(appElement, kAXExtrasMenuBarAttribute as String)
    }

    /// Reads `AXFrame` in one AX message, returning `.unsupported` only when `AXFrame`
    /// is unsupported so callers can re-arm the deadline before falling back to position + size.
    static func axFrameAttributeResult(of element: AXUIElement) -> AXFrameReadResult {
        var raw: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, "AXFrame" as CFString, &raw)
        if status == .success {
            guard let raw else { return .absent }
            guard CFGetTypeID(raw) == AXValueGetTypeID() else { return .error(.failure) }
            var rect = CGRect.zero
            guard AXValueGetValue(unsafeDowncast(raw, to: AXValue.self), .cgRect, &rect) else {
                return .error(.failure)
            }
            return .value(rect)
        }
        if status == .attributeUnsupported { return .unsupported }
        if status == .noValue { return .absent }
        return .error(status)
    }

    /// Reads `AXPosition` in one AX message.
    static func positionAttributeResult(of element: AXUIElement) -> AXReadResult<CGPoint> {
        switch copyAttributeResult(element, kAXPositionAttribute) {
        case let .value(raw):
            guard CFGetTypeID(raw) == AXValueGetTypeID() else { return .error(.failure) }
            var point = CGPoint.zero
            guard AXValueGetValue(unsafeDowncast(raw, to: AXValue.self), .cgPoint, &point) else {
                return .error(.failure)
            }
            return .value(point)
        case .absent:
            return .absent
        case let .error(status):
            return .error(status)
        }
    }

    /// Reads `AXSize` in one AX message.
    static func sizeAttributeResult(of element: AXUIElement) -> AXReadResult<CGSize> {
        switch copyAttributeResult(element, kAXSizeAttribute) {
        case let .value(raw):
            guard CFGetTypeID(raw) == AXValueGetTypeID() else { return .error(.failure) }
            var size = CGSize.zero
            guard AXValueGetValue(unsafeDowncast(raw, to: AXValue.self), .cgSize, &size) else {
                return .error(.failure)
            }
            return .value(size)
        case .absent:
            return .absent
        case let .error(status):
            return .error(status)
        }
    }
}
