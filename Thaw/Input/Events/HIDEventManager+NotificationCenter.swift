//
//  HIDEventManager+NotificationCenter.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3
//

import AppKit
import Foundation
import MenuBarModel

extension HIDEventManager {
    func enqueueNotificationCenterActivation(_ request: NotificationCenterActivation.Request) {
        appState?.menuBarManager.noteUserRevealOwnership()
        notificationCenterActivation.enqueue(request)
    }

    func performNotificationCenterActivation(
        _ request: NotificationCenterActivation.Request,
        pause: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async {
        guard let appState, NotificationCenterActivation.isBridgeEnabled() else { return }
        let controller = appState.menuBarManager.sectionController
        let events = switch request {
        case let .clock(point): NotificationCenterEventReplay.clockClick(at: point)
        case let .shortcut(hotkey): NotificationCenterEventReplay.shortcut(hotkey)
        }
        guard !events.isEmpty else { return }
        guard let lease = notificationCenterLease() else { return }
        let trustGeneration = AccessibilityTrustGeneration.current
        await notificationCenterActivation.replay(
            begin: { [weak self] in
                guard let self, !activeTaps.isStoodDown, activeTaps.isTrusted(),
                      AccessibilityTrustGeneration.current == trustGeneration
                else { return .unavailable }
                guard controller.shouldBridgeClockActivation else { return .notRequired }
                let acquired = lease.begin()
                if acquired == .unavailable {
                    Self.diagLog.warning("Notification Center activation could not release concealment")
                }
                return acquired
            },
            restore: lease.restore,
            ready: { (controller as? RebrabSectionController)?.isReadyForClockReplay ?? true },
            send: { [weak self] in
                guard let self, !activeTaps.isStoodDown, activeTaps.isTrusted(),
                      AccessibilityTrustGeneration.current == trustGeneration
                else {
                    Self.diagLog.warning("Notification Center activation aborted before send: Accessibility revoked")
                    return false
                }
                guard NotificationCenterActivation.isBridgeEnabled(),
                      appState.menuBarManager.sectionController === controller,
                      isCurrentActivationTarget(request) else { return false }
                activeTaps.postNotificationCenterEvents(events)
                Self.diagLog.debug("Notification Center activation replayed without capture")
                return true
            },
            pause: pause
        )
    }

    /// Recheck cached geometry after settling. A changed display, target or shortcut
    /// must never redirect the synthesized input to a different command.
    private func isCurrentActivationTarget(_ request: NotificationCenterActivation.Request) -> Bool {
        switch request {
        case let .clock(point): visibleClock(at: point) != nil
        case let .shortcut(hotkey): notificationCenterHotkeys.contains(hotkey)
        }
    }

    private func visibleClock(at point: CGPoint) -> MenuBarItem? {
        guard let appState, let clock = Self.systemClockItem(
            at: point,
            in: (onScreenItems?.items ?? []) + appState.itemManager.managedItems,
            menuBarBands: clockMenuBarBands
        ), appState.menuBarManager.sectionController.section(for: clock) == .visible else { return nil }
        return clock
    }

    /// Cancel pending activations immediately. The taps balance any outstanding
    /// mouse and key releases before stopping.
    func notificationCenterPreferenceChanged() {
        if !NotificationCenterActivation.isBridgeEnabled() {
            notificationCenterInput.markClockPressBalanceOnly()
            notificationCenterActivation.cancel()
        }
        synchronizeClockActivationTap()
        synchronizeNotificationCenterHotkeyTap()
    }

    /// A release that ran to its bound is logged as a warning.
    func makeNotificationCenterActivation() -> NotificationCenterActivation {
        NotificationCenterActivation(
            activate: { [weak self] request in
                await self?.performNotificationCenterActivation(request)
            },
            report: { outcome in
                switch outcome {
                case .panelOpened, .panelClosed:
                    Self.diagLog.debug("Notification Center release ended: \(String(describing: outcome))")
                case .panelNeverOpened, .panelDidNotClose:
                    Self.diagLog.warning("Notification Center release ran to its bound: \(String(describing: outcome))")
                }
            }
        )
    }

    /// The one way concealment is released for an activation and put back:
    /// lift the restriction and hold layout still meanwhile. No cover: the bar
    /// changes its own look as Notification Center opens, so a band painted
    /// from the bar as it was shows up as a discoloured strip.
    private func notificationCenterLease() -> (begin: () -> NotificationCenterActivation.Lease, restore: () -> Void)? {
        guard let appState else { return nil }
        let controller = appState.menuBarManager.sectionController
        return (
            begin: {
                guard controller.beginClockActivationBridge(scope: .global) else {
                    return .unavailable
                }
                appState.itemManager.beginNotificationCenterLayoutSuspension()
                return .acquired
            },
            restore: {
                controller.endClockActivationBridge()
                appState.itemManager.endNotificationCenterLayoutSuspension()
            }
        )
    }

    /// Claims a physical Clock click while the restriction is held: the pair is
    /// consumed here and the activation replayed once concealment is released.
    func handleClockActivation(_ event: CGEvent) -> CGEvent? {
        guard !NotificationCenterEventReplay.isReplay(event) else { return event }

        if event.type == .leftMouseDragged, notificationCenterInput.hasClockPress {
            if !notificationCenterInput.hasBalanceOnlyClockPress {
                notificationCenterInput.dragClockPress(to: event.location)
            }
            return nil
        }
        if event.type == .leftMouseUp, notificationCenterInput.hasClockPress {
            return handleClockMouseUp(event)
        }
        guard event.type == .leftMouseDown else { return event }
        if notificationCenterInput.hasBalanceOnlyClockPress {
            activeTaps.cancelOwedClockDeadline()
        }
        notificationCenterInput.discardClockPress()
        // A context click or Command-drag belongs to macOS. Replaying it as a plain
        // left click would perform a different action and unnecessarily show the bar.
        guard event.flags.isDisjoint(with: Self.clockModifiers),
              isEnabled, !activeTaps.isStoodDown, activeTaps.isTrusted(), let appState else { return event }
        let controller = appState.menuBarManager.sectionController
        guard controller.shouldBridgeClockActivation || notificationCenterActivation.isBusy else { return event }
        // No AX walk, display query, or capture runs in this synchronous tap.
        guard NotificationCenterActivation.isBridgeEnabled(), let clock = visibleClock(at: event.location) else { return event }
        // No release until a click completes. A drag or a long hold must not expose the bar.
        notificationCenterInput.beginClockPress(at: event.location, bounds: clock.bounds)
        return nil
    }

    private static let clockModifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]

    private func handleClockMouseUp(_ event: CGEvent) -> CGEvent? {
        if notificationCenterInput.hasBalanceOnlyClockPress {
            notificationCenterInput.discardClockPress()
            activeTaps.cancelOwedClockDeadline()
            return nil
        }
        guard !activeTaps.isStoodDown, activeTaps.isTrusted() else {
            notificationCenterInput.discardClockPress()
            notificationCenterActivation.cancel()
            return nil
        }
        if let point = notificationCenterInput.endClockPress(at: event.location),
           event.flags.isDisjoint(with: Self.clockModifiers), isEnabled,
           NotificationCenterActivation.isBridgeEnabled(), visibleClock(at: point) != nil,
           notificationCenterActivation.isBusy || appState?.menuBarManager.sectionController.shouldBridgeClockActivation == true,
           let lease = notificationCenterLease() {
            notificationCenterActivation.prepareLease(begin: lease.begin, restore: lease.restore)
            enqueueNotificationCenterActivation(.clock(point))
        }
        return nil
    }

    /// Bridges the Notification Center shortcut while the assertion is held; other input passes through.
    func handleNotificationCenterHotkey(_ event: CGEvent) -> CGEvent? {
        if NotificationCenterEventReplay.isReplay(event) {
            return event
        }

        let hotkey = notificationCenterHotkeys.first { $0.matches(event) }
        // Check live trust only when a Notification Center shortcut actually matched (Opus N4).
        let trusted = hotkey != nil && !activeTaps.isStoodDown && activeTaps.isTrusted()
        let needsBridge = trusted && NotificationCenterActivation.isBridgeEnabled()
            && (notificationCenterActivation.isBusy || appState?.menuBarManager.sectionController.shouldBridgeClockActivation == true)
        let disposition = notificationCenterInput.key(
            type: event.type,
            code: CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode)),
            isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
            matches: hotkey != nil,
            shouldBridge: isEnabled && trusted && needsBridge
        )
        switch disposition {
        case .passThrough:
            return event
        case .consume:
            return nil
        case .activate:
            if trusted, let hotkey {
                enqueueNotificationCenterActivation(.shortcut(hotkey))
            }
            return nil
        }
    }
}
