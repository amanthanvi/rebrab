//
//  AXReader.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import ThawAXCore

/// Reads the menu bar out of the Accessibility tree. Read-only, and in its own
/// process so a wedged status-item app blocks this helper, not the app's main
/// thread. Reports attributes verbatim; identity is assembled by the app.
enum AXReader {
    /// One hung app must not stall the whole walk.
    private static let messagingTimeout = AXPrimitives.defaultMessagingTimeout
    /// Fallback ceiling when the request names none. Children taller than this
    /// are popovers or panels, not status items.
    private static let defaultMaximumItemHeight: CGFloat = 40

    /// Answers one request. Every branch reports trust, so the app can fall
    /// back to its own reads when the helper was never granted Accessibility.
    static func serve(_ request: AXHelperRequest) -> AXHelperReply {
        switch request {
        case let .enumerate(enumerateRequest):
            return .enumerate(enumerate(enumerateRequest))
        case let .applicationMenuFrames(pid):
            guard AXIsProcessTrusted() else {
                return .applicationMenuFrames(frames: nil, accessibilityTrusted: false)
            }
            let frames = AXPrimitives.applicationMenuFrames(pid: pid, messagingTimeout: messagingTimeout)
            return .applicationMenuFrames(frames: frames, accessibilityTrusted: true)
        case let .hitTest(x, y):
            guard AXIsProcessTrusted() else {
                return .hitTest(nil, accessibilityTrusted: false)
            }
            return .hitTest(hitTest(at: CGPoint(x: x, y: y)), accessibilityTrusted: true)
        case .pressStatusItem, .showStatusItemMenu, .pressHostedItem:
            // Protected presses run exclusively in-process via InProcessPressExecutor so authorization
            // and identity checks can be re-evaluated immediately before AXUIElementPerformAction.
            return .press(pressed: false, accessibilityTrusted: AXIsProcessTrusted())
        }
    }

    static func enumerate(_ request: AXEnumerateRequest) -> AXEnumerateReply {
        let trusted = AXIsProcessTrusted()
        guard trusted else {
            return AXEnumerateReply(
                items: [],
                completed: false,
                accessibilityTrusted: false,
                errorDescription: "accessibilityNotTrusted"
            )
        }

        let deadline = request.deadlineSeconds.map { Date().addingTimeInterval($0) }
        let displayBounds = request.displayID.map { CGDisplayBounds($0) }
        let maximumItemHeight = CGFloat(request.maximumItemHeight ?? Double(defaultMaximumItemHeight))
        // Background-only apps can't show items, so they wait for the rest.
        let apps = AXWalkSchedule.ordered(runningApplications().filter { !$0.isTerminated }) {
            $0.activationPolicy == .prohibited
        }
        let reads = AXWalkSchedule.map(apps.count, limit: AXWalkSchedule.concurrency) { index in
            if let deadline, Date() >= deadline {
                return (items: [AXItemObservation](), completed: false)
            }
            return read(apps[index], deadline: deadline, displayBounds: displayBounds, maximumItemHeight: maximumItemHeight)
        }
        let observations = reads.flatMap(\.items)
        let completed = reads.allSatisfy(\.completed)

        return AXEnumerateReply(
            items: observations,
            completed: completed,
            accessibilityTrusted: true
        )
    }

    /// One app's status items. completed is false when the deadline passed between its children.
    private static func read(
        _ app: NSRunningApplication,
        deadline: Date?,
        displayBounds: CGRect?,
        maximumItemHeight: CGFloat
    ) -> (items: [AXItemObservation], completed: Bool) {
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, messagingTimeout)
        guard let bar = AXPrimitives.elementAttribute(appElement, kAXExtrasMenuBarAttribute as String) else {
            return ([], true)
        }
        // Elements read from the app take the system's default of several seconds, not the app element's.
        AXUIElementSetMessagingTimeout(bar, messagingTimeout)
        let overflow = AXPrimitives.elementAttribute(bar, "AXOverflowButton")
        // Builds without AXOverflowButton still mark the chevron by its role.
        let isMenuBarAgent = app.bundleIdentifier == "com.apple.MenuBarAgent"
        var observations: [AXItemObservation] = []
        for child in AXPrimitives.children(of: bar) {
            if let deadline, Date() >= deadline {
                return (observations, false)
            }
            let item: AXItemObservation? = autoreleasepool {
                AXUIElementSetMessagingTimeout(child, messagingTimeout)
                guard let reported = AXPrimitives.frame(of: child), !reported.isNull, !reported.isEmpty else { return nil }
                guard let frame = AXPrimitives.itemFrame(reported, maximumHeight: maximumItemHeight) else { return nil }
                if let displayBounds, !AXPrimitives.frame(frame, isWithin: displayBounds) {
                    return nil
                }
                return observation(
                    of: child, app: app, frame: frame,
                    isOverflowControl: overflow.map { CFEqual($0, child) } ?? false
                        || isMenuBarAgent && AXPrimitives.isMenuBarAgentOverflowRole(
                            AXPrimitives.stringAttribute(child, kAXRoleAttribute)
                        )
                )
            }
            if let item {
                observations.append(item)
            }
        }
        return (observations, true)
    }

    private static func observation(
        of child: AXUIElement, app: NSRunningApplication, frame: CGRect, isOverflowControl: Bool
    ) -> AXItemObservation {
        let labels = AXRawElementLabels.extract(from: child, stableIdentifier: stableIdentifier)
        return AXItemObservation(
            bundleID: app.bundleIdentifier,
            processName: app.localizedName,
            ownerPID: AXPrimitives.pid(of: child) ?? app.processIdentifier,
            identifier: labels.identifier,
            accessibilityDescription: labels.accessibilityDescription,
            title: labels.title,
            help: AXPrimitives.stringAttribute(child, kAXHelpAttribute),
            frame: frame,
            isOverflowControl: isOverflowControl,
            childIdentifier: labels.childIdentifier,
            childDescription: labels.childDescription
        )
    }

    /// Every running application, looked up fresh by pid.
    ///
    /// Not NSWorkspace.shared.runningApplications, which this process never
    /// refreshes, even with the main run loop running.
    private static func runningApplications() -> [NSRunningApplication] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return NSWorkspace.shared.runningApplications }
        // Headroom for processes started between the two calls.
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard filled > 0 else { return NSWorkspace.shared.runningApplications }
        return pids.prefix(Int(filled)).compactMap { NSRunningApplication(processIdentifier: $0) }
    }

    // MARK: - Pointer reads and presses

    private static func hitTest(at point: CGPoint) -> AXHitTestResult? {
        guard let element = AXPrimitives.hitTestElement(at: point, messagingTimeout: messagingTimeout),
              let pid = AXPrimitives.pid(of: element)
        else {
            return nil
        }
        return AXHitTestResult(pid: pid, role: AXPrimitives.stringAttribute(element, kAXRoleAttribute))
    }

    /// A trimmed, stable AXIdentifier, or nil when the value is blank or a
    /// per-launch placeholder.
    private static func stableIdentifier(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, isStableAXIdentifier(trimmed) else { return nil }
        return trimmed
    }
}
