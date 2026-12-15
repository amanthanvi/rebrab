//
//  AXPrimitives.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Shared raw AX operations keep app and helper walks consistent using only system frameworks.
/// The helper calls them directly; the app reaches them through AXHelpers.
public enum AXPrimitives {
    /// Bound AX round trips below the system's roughly six-second timeout so one hung app cannot stall reads or presses.
    public static let defaultMessagingTimeout: Float = 0.25

    // MARK: - Open menus

    /// The window layer the window server puts open menus on.
    private static let popupMenuWindowLayer = 101

    /// Whether the process has an open menu on screen, which distinguishes an
    /// owner busy tracking the menu it just opened from one that is hung.
    public static func isTrackingOpenMenu(pid: pid_t) -> Bool {
        autoreleasepool {
            guard let windows = CGWindowListCopyWindowInfo(
                .optionOnScreenOnly,
                kCGNullWindowID
            ) as? [[String: Any]] else {
                return false
            }
            return windows.contains { window in
                window[kCGWindowLayer as String] as? Int == popupMenuWindowLayer &&
                    window[kCGWindowOwnerPID as String] as? pid_t == pid
            }
        }
    }

    // MARK: - Presses

    /// Result of attempting a commit-gated AX press.
    public enum AXPressCommitResult: Equatable, Sendable {
        case pressed
        case notPressed
        case refused
    }

    /// Sets the timeout on `element`, runs `mayCommit()` immediately before OS submission,
    /// and invokes `AXUIElementPerformAction` only when `mayCommit()` returns true.
    ///
    /// In-process NSMenu tracking can return cannotComplete after a successful press; out-of-process menus return success.
    /// Confirm the owner's menu through WindowServer to avoid retrying and closing it or clicking over it.
    @discardableResult
    public static func press(
        _ element: AXUIElement,
        action: String = kAXPressAction,
        messagingTimeout: Float = defaultMessagingTimeout,
        mayCommit: () -> Bool
    ) -> AXPressCommitResult {
        AXUIElementSetMessagingTimeout(element, messagingTimeout)
        return press(
            mayCommit: mayCommit,
            perform: { AXUIElementPerformAction(element, action as CFString) },
            ownerPID: { pid(of: element) }
        )
    }

    /// Commit-gated press ladder with closures so unit tests can pin the commit boundary
    /// right before `perform()`.
    @discardableResult
    public static func press(
        mayCommit: () -> Bool,
        perform: () -> AXError,
        ownerPID: () -> pid_t?
    ) -> AXPressCommitResult {
        guard mayCommit() else { return .refused }
        return press(perform: perform, ownerPID: ownerPID) ? .pressed : .notPressed
    }

    /// Attempts `action` across already-resolved candidate elements for one verified item,
    /// rechecking `mayCommit()` immediately before each `AXUIElementPerformAction` call.
    @discardableResult
    public static func pressResolvedElements(
        _ candidates: [AXUIElement],
        action: String = kAXPressAction,
        messagingTimeout: Float = defaultMessagingTimeout,
        mayCommit: () -> Bool
    ) -> AXPressCommitResult {
        for element in candidates {
            let outcome = press(element, action: action, messagingTimeout: messagingTimeout, mayCommit: mayCommit)
            if outcome != .notPressed {
                return outcome
            }
        }
        return .notPressed
    }

    /// The press ladder with the action and owner lookup as closures, so cannotComplete resolution can be tested.
    /// Query ownerPID only on cannotComplete to avoid an extra round trip on the common path.
    @discardableResult
    public static func press(
        perform: () -> AXError,
        ownerPID: () -> pid_t?
    ) -> Bool {
        switch perform() {
        case .success:
            return true
        case .cannotComplete:
            guard let pid = ownerPID() else { return false }
            return isTrackingOpenMenu(pid: pid)
        default:
            return false
        }
    }

    // MARK: - Frames

    /// Use the midpoint to attribute boundary-straddling frames to the display they mostly occupy.
    public static func frame(_ frame: CGRect, isWithin displayBounds: CGRect) -> Bool {
        // WindowServer parks unlaid-out items at x == -1; retain them in inventory for rescue despite no display match.
        if frame.origin.x == -1 {
            return true
        }
        return frame.midY >= displayBounds.minY &&
            frame.midY <= displayBounds.maxY &&
            frame.midX >= displayBounds.minX &&
            frame.midX <= displayBounds.maxX
    }

    /// The frame to inventory as a status item, or nil for a popover or panel.
    ///
    /// Some items report a box far taller than the bar, centred on it. Popovers hang below the
    /// bar; a box that also reaches above its display's top edge is a mis-sized item, so it is
    /// cut to the bar band its centre implies.
    public static func itemFrame(_ frame: CGRect, maximumHeight: CGFloat, displayTop: CGFloat?) -> CGRect? {
        guard frame.height > 0 else { return nil }
        if frame.height <= maximumHeight {
            return frame
        }
        guard let displayTop, frame.minY < displayTop else { return nil }
        let barHeight = 2 * (frame.midY - displayTop)
        guard barHeight > 0, barHeight <= maximumHeight else { return nil }
        return CGRect(x: frame.minX, y: displayTop, width: frame.width, height: barHeight)
    }

    /// itemFrame(_:maximumHeight:displayTop:) against the display under the frame's centre,
    /// looked up only for a frame over the ceiling.
    public static func itemFrame(_ frame: CGRect, maximumHeight: CGFloat) -> CGRect? {
        guard frame.height > maximumHeight else {
            return itemFrame(frame, maximumHeight: maximumHeight, displayTop: nil)
        }
        var display: CGDirectDisplayID = 0
        var count: UInt32 = 0
        let center = CGPoint(x: frame.midX, y: frame.midY)
        let top = CGGetDisplaysWithPoint(center, 1, &display, &count) == .success && count == 1
            ? CGDisplayBounds(display).minY
            : nil
        return itemFrame(frame, maximumHeight: maximumHeight, displayTop: top)
    }

    /// The element's frame, preferring AXFrame and falling back to
    /// AXPosition plus AXSize for elements that do not vend it.
    public static func frame(of element: AXUIElement) -> CGRect? {
        if let value = copyAttribute(element, "AXFrame"),
           CFGetTypeID(value) == AXValueGetTypeID()
        {
            var rect = CGRect.zero
            if AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cgRect, &rect) {
                return rect
            }
        }
        guard let positionValue = copyAttribute(element, kAXPositionAttribute),
              let sizeValue = copyAttribute(element, kAXSizeAttribute),
              CFGetTypeID(positionValue) == AXValueGetTypeID(),
              CFGetTypeID(sizeValue) == AXValueGetTypeID()
        else {
            return nil
        }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(positionValue, to: AXValue.self), .cgPoint, &origin),
              AXValueGetValue(unsafeDowncast(sizeValue, to: AXValue.self), .cgSize, &size)
        else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }

    /// The element's top-left corner, or nil when it did not answer with a point.
    public static func position(of element: AXUIElement, messagingTimeout: Float = defaultMessagingTimeout) -> CGPoint? {
        AXUIElementSetMessagingTimeout(element, messagingTimeout)
        guard let value = copyAttribute(element, kAXPositionAttribute), CFGetTypeID(value) == AXValueGetTypeID() else {
            return nil
        }
        var point = CGPoint.zero
        return AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cgPoint, &point) ? point : nil
    }

    // MARK: - Attribute reads

    public static func copyAttribute(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        return value
    }

    public static func elementAttribute(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = copyAttribute(element, attribute),
              CFGetTypeID(value) == AXUIElementGetTypeID()
        else {
            return nil
        }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    public static func children(of element: AXUIElement) -> [AXUIElement] {
        (copyAttribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }

    public static func stringAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
        guard let value = copyAttribute(element, attribute) as? String, !value.isEmpty else {
            return nil
        }
        return value
    }

    public static func pid(of element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return nil }
        return pid
    }

    public static func parent(of element: AXUIElement) -> AXUIElement? {
        elementAttribute(element, kAXParentAttribute as String)
    }

    public static func role(of element: AXUIElement) -> String? {
        stringAttribute(element, kAXRoleAttribute as String)
    }

    // MARK: - Application menus

    /// Frames of the app's menu bar titles, or nil when the menu bar could
    /// not be read at all.
    public static func applicationMenuFrames(
        pid: pid_t,
        messagingTimeout: Float = defaultMessagingTimeout
    ) -> [CGRect]? {
        autoreleasepool {
            let appElement = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appElement, messagingTimeout)
            guard let menuBar = elementAttribute(appElement, kAXMenuBarAttribute as String) else {
                return nil
            }
            return children(of: menuBar).compactMap { frame(of: $0) }
        }
    }

    /// Whether pid is this process. AppKit answers AX reads of a process's own
    /// elements in-process, and it is not thread-safe, so such reads must run
    /// on the main thread.
    public static func isOwnProcess(_ pid: pid_t) -> Bool {
        pid == getpid()
    }

    // MARK: - MenuBarAgent

    /// The MenuBarAgent's process, which publishes the system status items.
    public static func menuBarAgentPID() -> pid_t? {
        NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.apple.MenuBarAgent"
        ).first?.processIdentifier
    }

    /// The extras menu bar of the MenuBarAgent, or nil when the agent is not
    /// running or its bar cannot be read.
    public static func menuBarAgentExtrasBar(
        messagingTimeout: Float = defaultMessagingTimeout
    ) -> AXUIElement? {
        guard let pid = menuBarAgentPID() else { return nil }
        return extrasMenuBar(pid: pid, messagingTimeout: messagingTimeout)
    }

    /// Whether a direct child of MenuBarAgent's extras bar with this AXRole is
    /// the overflow chevron. MenuBarAgent hosts every real status item in an
    /// AXGroup and the chevron alone as a bare AXButton. Roles are never
    /// localized, so this holds whatever language the bar is drawn in.
    public static func isMenuBarAgentOverflowRole(_ role: String?) -> Bool {
        role == kAXButtonRole
    }

    /// The extras menu bar of one application.
    public static func extrasMenuBar(
        pid: pid_t,
        messagingTimeout: Float = defaultMessagingTimeout
    ) -> AXUIElement? {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, messagingTimeout)
        return elementAttribute(appElement, kAXExtrasMenuBarAttribute as String)
    }

    /// How an app answers when asked for its extras menu bar, for diagnostics:
    /// the code tells a refusal apart from an app that has none.
    public static func extrasMenuBarReadResult(pid: pid_t, messagingTimeout: Float = defaultMessagingTimeout) -> AXError {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, messagingTimeout)
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(appElement, kAXExtrasMenuBarAttribute as CFString, &value)
    }

    // MARK: - Hit testing

    /// Hit-tests global screen coordinates without mutating the process-wide systemWide timeout,
    /// applying `messagingTimeout` directly to the returned element so later attribute reads stay bounded.
    public static func hitTestElement(
        at point: CGPoint,
        messagingTimeout: Float = defaultMessagingTimeout
    ) -> AXUIElement? {
        autoreleasepool {
            let systemWide = AXUIElementCreateSystemWide()
            var element: AXUIElement?
            guard AXUIElementCopyElementAtPosition(
                systemWide,
                Float(point.x),
                Float(point.y),
                &element
            ) == .success, let element else {
                return nil
            }
            AXUIElementSetMessagingTimeout(element, messagingTimeout)
            return element
        }
    }
}
