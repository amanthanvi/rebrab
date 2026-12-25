//
//  MenuBarAXQueries.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import CoreGraphics
import Foundation
import MenuBarModel
import ThawAXClient
import ThawAXCore

/// Pointer-path AX reads and presses, kept off the main thread: the input taps
/// run there, so an AX round trip would stall every click until the app answered.
/// They run in the AX helper when enabled, otherwise on the concurrent pool.
/// The helper gives them their own lanes, so they never queue behind a walk.
nonisolated enum MenuBarAXQueries {
    /// A pointer read that takes longer than this is no use to the pointer.
    private static let timeoutSeconds = 1.0

    private static let diagLog = DiagLog(category: "MenuBarAXQueries")

    /// Outcome of sending one request to `ThawAXHelper`, separating definite non-dispatch
    /// (helper off or untrusted) from uncertain delivery (timeout, cancellation, helper exit).
    enum HelperCallOutcome: Sendable {
        case replied(AXHelperReply)
        case notDispatched
        case timedOut
        case cancelled
        case processExited
    }

    /// Sends request to the helper, classifying the reply so callers can distinguish
    /// definite non-dispatch from uncertain delivery.
    private static func viaHelperOutcome(_ request: AXHelperRequest) async -> HelperCallOutcome {
        guard let client = MenuBarAXSubprocess.client else { return .notDispatched }
        for attempt in 1 ... 2 {
            do {
                let reply = try await client.send(request, timeoutSeconds: timeoutSeconds)
                guard reply.accessibilityTrusted else { return .notDispatched }
                return .replied(reply)
            } catch AXSubprocessError.superseded where attempt == 1 {
                continue
            } catch is CancellationError {
                return .cancelled
            } catch AXSubprocessError.helperExited {
                diagLog.error("helper exited mid-request")
                return .processExited
            } catch AXSubprocessError.helperNotRunning, AXSubprocessError.helperUnavailable {
                return .notDispatched
            } catch {
                diagLog.error("helper request failed: \(DiagnosticLogger.errorCode(error))")
                return .timedOut
            }
        }
        return .timedOut
    }

    /// Sends a read-only request to the helper, or returns nil so the caller reads
    /// in-process: helper off, unusable, or never granted Accessibility.
    private static func viaHelper(_ request: AXHelperRequest) async -> AXHelperReply? {
        if case let .replied(reply) = await viaHelperOutcome(request) {
            return reply
        }
        return nil
    }

    /// Policy bridge enforcing that any helper-backed press forbids in-process fallback
    /// on `.uncertain` (timeout, cancellation, helper exit) and revalidates `authorization`
    /// before any `.notDispatched` fallback.
    static func dispatchPressWithHelperPolicy(
        authorization: PressAuthorization,
        sendHelper: () async -> HelperCallOutcome,
        inProcessFallback: () async -> PressDispatchOutcome
    ) async -> PressDispatchOutcome {
        if let reason = authorization.refusalReason() {
            return .refused(reason)
        }
        switch await sendHelper() {
        case let .replied(.press(pressed, _)):
            return pressed ? .delivered(reactionObserved: false) : .notDispatched
        case .replied:
            return .uncertain
        case .timedOut, .cancelled, .processExited:
            return .uncertain
        case .notDispatched:
            if let reason = authorization.refusalReason() {
                return .refused(reason)
            }
            return await inProcessFallback()
        }
    }

    // MARK: Application menu

    /// Frames of the app's menu bar titles, or nil when they could not be read.
    @concurrent
    static func applicationMenuFrames(pid: pid_t) async -> [CGRect]? {
        if case let .applicationMenuFrames(frames, _) = await viaHelper(.applicationMenuFrames(pid: pid)) {
            return frames
        }
        return AXPrimitives.applicationMenuFrames(pid: pid)
    }

    // MARK: Foreign widget hit-test

    /// An unanswered hit cannot prove that a full-screen bar has slid into place.
    enum PointerHit: Equatable, Sendable {
        case bar
        case foreign
        case unknown
    }

    @concurrent
    static func pointerHit(at point: CGPoint) async -> PointerHit {
        let hit: AXHitTestResult? = if case let .hitTest(result, _) = await viaHelper(.hitTest(x: point.x, y: point.y)) {
            result
        } else if let element = AXHelpers.element(at: point),
                  let pid = AXHelpers.pid(for: element)
        {
            AXHitTestResult(pid: pid, role: AXHelpers.roleString(for: element))
        } else {
            nil
        }
        guard let hit, hit.pid > 0, hit.pid != getpid() else { return .unknown }
        // SystemUIServer, and on macOS 27 MenuBarAgent, render the menu bar
        // background, so a hit on them is empty menu bar space. WindowServer
        // renders menu bar surfaces too but has no bundle identifier.
        switch NSRunningApplication(processIdentifier: hit.pid)?.bundleIdentifier {
        case "com.apple.systemuiserver", SharedConstants.menuBarHostingBundleID:
            return .bar
        default:
            break
        }
        if isWindowServer(hit.pid) {
            return .unknown
        }
        // Between File/Edit/View the front app's menu bar answers with its own
        // PID but a menu-bar-class role; that is the app's menu, not a widget.
        switch hit.role {
        case "AXMenuBar":
            return .bar
        case "AXMenu", "AXMenuItem", "AXMenuBarItem":
            return .unknown
        default:
            return .foreign
        }
    }

    private static func isWindowServer(_ pid: pid_t) -> Bool {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let length = buffer.withUnsafeMutableBufferPointer { pointer -> Int32 in
            guard let base = pointer.baseAddress else { return -1 }
            return proc_name(pid, base, UInt32(pointer.count))
        }
        guard length > 0 else { return false }
        let name = buffer.prefix { $0 != 0 }.map(UInt8.init)
        return String(bytes: name, encoding: .utf8) == "WindowServer"
    }

    // MARK: Presses

    #if DEBUG
    /// Stands in for `statusItemsHaveMenus` in tests, which never read a live app.
    @TaskLocal static var statusItemsHaveMenusOverride: (@Sendable (pid_t) -> Bool)?
    #endif

    /// Whether every status item in pid's own bar shows a menu before anyone opens it. AppKit lists the menu of an item
    /// that has one as its child; an item that runs an action, such as a toggle, lists none. All of an app's items must
    /// agree, so a sibling's menu never stands for this item's.
    @concurrent
    static func statusItemsHaveMenus(pid: pid_t) async -> Bool {
        #if DEBUG
        if let override = statusItemsHaveMenusOverride { return override(pid) }
        if MenuBarItemManager.isRunningInTestHost { return false }
        #endif
        guard pid > 0, !AXPrimitives.isOwnProcess(pid), let bar = AXPrimitives.extrasMenuBar(pid: pid) else { return false }
        let items = AXPrimitives.children(of: bar)
        return !items.isEmpty && items.allSatisfy { item in
            AXUIElementSetMessagingTimeout(item, AXPrimitives.defaultMessagingTimeout)
            return AXPrimitives.children(of: item).contains { AXPrimitives.role(of: $0) == kAXMenuRole }
        }
    }

    /// Presses one of pid's own status items via the bounded in-process executor with
    /// positive identity and a synchronized commit check right before `AXUIElementPerformAction`.
    /// Never routes through `MenuBarAXSubprocess.client`.
    static func pressStatusItem(
        pid: pid_t,
        match: AXStatusItemMatch,
        authorization: PressAuthorization
    ) async -> PressDispatchOutcome {
        await InProcessPressExecutor.pressStatusItem(
            pid: pid,
            match: match,
            action: kAXPressAction,
            authorization: authorization
        )
    }

    /// Opens the menu a right click would open on one of pid's status items via the
    /// bounded in-process executor with positive identity and commit-time authorization.
    /// Never routes through `MenuBarAXSubprocess.client`.
    static func showStatusItemMenu(
        pid: pid_t,
        match: AXStatusItemMatch,
        authorization: PressAuthorization
    ) async -> PressDispatchOutcome {
        await InProcessPressExecutor.pressStatusItem(
            pid: pid,
            match: match,
            action: kAXShowMenuAction,
            authorization: authorization
        )
    }

    /// Presses one verified status item MenuBarAgent hosts on behalf of sourcePID via
    /// the bounded in-process executor. Never routes through `MenuBarAXSubprocess.client`.
    static func pressHostedItem(
        sourcePID: pid_t,
        match: AXStatusItemMatch,
        authorization: PressAuthorization
    ) async -> PressDispatchOutcome {
        await InProcessPressExecutor.pressHostedItem(
            sourcePID: sourcePID,
            match: match,
            authorization: authorization
        )
    }

    /// Process-scoped hosted press for lock-free `rebrab://proxy-press?bundle=X`, gated on
    /// `authorization` (`.processOnly`) via the bounded in-process executor.
    /// Never routes through `MenuBarAXSubprocess.client`.
    static func pressHostedItemByProcess(
        sourcePID: pid_t,
        authorization: PressAuthorization
    ) async -> PressDispatchOutcome {
        await InProcessPressExecutor.pressHostedItemByProcess(
            sourcePID: sourcePID,
            authorization: authorization
        )
    }

    // MARK: Revealed items

    /// Waits until MenuBarAgent draws one of pid's items and pid has a status item a press can
    /// reach, its own or one MenuBarAgent hosts for it, and returns whether both held before
    /// timeout. A shown item can take a moment to be drawn and to reach Accessibility, and under
    /// an auto-hidden bar that is out of sight it does not reach it at all.
    @concurrent
    static func waitForDrawnStatusItem(pid: pid_t, timeout: Duration) async -> Bool {
        guard pid > 0 else { return false }
        let start = ContinuousClock.now
        while !isDrawn(pid: pid) || !hasPressableStatusItem(pid: pid) {
            guard !Task.isCancelled, start.duration(to: .now) < timeout else {
                diagLog.debug("pid \(pid) had no drawn, pressable status item within \(timeout)")
                return false
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        diagLog.debug("pid \(pid) has a drawn, pressable status item after \(start.duration(to: .now))")
        return true
    }

    private static func isDrawn(pid: pid_t) -> Bool {
        AXPrimitives.menuBarAgentDrawnOwners()?.contains(pid) == true
    }

    private static func hasPressableStatusItem(pid: pid_t) -> Bool {
        // AppKit answers a read of Rebrab's own bar on the calling thread, which isn't safe off the main one.
        if AXPrimitives.isOwnProcess(pid) { return true }
        if let bar = AXPrimitives.extrasMenuBar(pid: pid), !AXPrimitives.children(of: bar).isEmpty {
            return true
        }
        guard let host = AXPrimitives.menuBarAgentExtrasBar() else { return false }
        return AXPrimitives.children(of: host).contains { AXPrimitives.pid(of: $0) == pid }
    }
}
