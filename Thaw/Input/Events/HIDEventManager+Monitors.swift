//
//  HIDEventManager+Monitors.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// The NSEvent monitors' handlers and the live monitors built around them. HIDMonitorSet decides which run.
extension HIDEventManager {
    // MARK: Monitors

    /// The live monitor for a kind: every one watches this app and every other one (universal). The press monitor
    /// passes each physical press on once; the rest pass every event on. None is started here.
    static func liveMonitor(_ kind: HIDMonitor, handler: @escaping HIDMonitorSet.Handler) -> any EventMonitorProtocol {
        switch kind {
        case .mouseDown:
            EventMonitor.universalOncePerPress(for: kind.eventMask, handler: handler)
        case .mouseUp, .rightMouseUp, .mouseDragged, .scrollWheel:
            EventMonitor.universal(for: kind.eventMask, handler: handler)
        }
    }

    /// The handler for each kind. Every one is an observer: the event always continues on to whoever it was aimed at.
    func handler(for kind: HIDMonitor) -> HIDMonitorSet.Handler {
        switch kind {
        case .mouseDown:
            // Every left and right press, wherever it lands.
            { [weak self] event in
                self?.receiveMouseDown(event)
                return event
            }
        case .mouseUp:
            // The left button coming back up ends any item drag and raises a control-item menu a control-click asked for.
            { [weak self] event in
                if let self, isEnabled {
                    flushPendingControlItemContextMenu()
                    handleMenuBarItemDragStop()
                }
                return event
            }
        case .rightMouseUp:
            // The right button coming back up is when a right-click on the Thaw icon raises its menu.
            { [weak self] event in
                if let self, isEnabled {
                    flushPendingControlItemContextMenu()
                }
                return event
            }
        case .mouseDragged:
            // A left-button drag may be the start of an item move.
            { [weak self] event in
                if let self, isEnabled, Self.dragMayMoveItem(modifiers: event.modifierFlags, isDragging: isDraggingMenuBarItem), let appState, NSScreen.activeMenuBarScreenOrMain != nil {
                    handleMenuBarItemDragStart(with: event, appState: appState)
                }
                return event
            }
        case .scrollWheel:
            // A scroll can reveal or hide the hidden section. The monitor runs only while Show on scroll is on.
            { [weak self] event in
                if let self, isEnabled, configuration.showOnScroll, let appState {
                    handleShowOnScroll(with: event, appState: appState)
                }
                return event
            }
        }
    }

    /// Brings the NSEvent monitors in line with what's wanted now: none while disabled, the scroll monitor only while
    /// Show on scroll is on.
    func synchronizeMonitors(cause: HIDMonitorSet.Cause) {
        monitorSet.synchronize(
            wanted: HIDMonitor.wantedMonitors(isEnabled: isEnabled, showOnScroll: configuration.showOnScroll),
            cause: cause
        )
    }

    /// Follows Show on scroll, replacing any earlier observation. It reads configuration weakly each time, so it
    /// follows the settings performSetup(with:) hands over, and a change made while disabled is picked up by the next
    /// enable (synchronizeMonitors() wants nothing until then).
    func startMonitorSettingsObservation() {
        monitorSet.observe(showOnScroll: { [weak self] in
            self?.configuration.showOnScroll
        }, onChange: { [weak self] in
            self?.synchronizeMonitors(cause: .setting)
        })
    }

    /// Everything the manager does in response to a press.
    func receiveMouseDown(_ event: NSEvent) {
        if let cgEvent = event.cgEvent, NotificationCenterEventReplay.isReplay(cgEvent) {
            return
        }
        guard isEnabled, let appState else {
            return
        }
        // Prefer the screen the mouse is physically on so clicks on the external
        // monitor's menu bar are processed against the correct display geometry.
        // Fall back to the active-menu-bar screen when the mouse screen cannot
        // be determined.
        // getMenuBarHeight() is not used as a gate here because it may
        // return nil transiently during startup (before the Window Server has
        // populated the menu bar window list). The downstream hit-testing in
        // isMouseInsideMenuBar() / isMouseInsideEmptyMenuBarSpace() handles the
        // case where the menu bar is genuinely absent (fullscreen app, etc.).
        guard let screen = NSScreen.screenWithMouseOrMain ?? NSScreen.screenWithActiveMenuBar else {
            return
        }
        // Cancel any pending secondary-context-menu task on every mouse-down so
        // a dismiss click or a follow-up click can't be raced by a previously
        // scheduled reveal that hasn't yet cleared its 100ms delay.
        pendingSecondaryContextMenuTask?.cancel()

        switch event.type {
        case .leftMouseDown:
            receiveLeftMouseDown(event, appState: appState, screen: screen)
        case .rightMouseDown:
            receiveRightMouseDown(event, appState: appState, screen: screen)
        default:
            // Not a press we subscribed to; nothing below applies.
            return
        }

        handlePreventShowOnHover(
            with: event,
            appState: appState,
            screen: screen
        )
        dismissMenuBarTooltip()

        // A click can move the active menu bar, even below the bar itself.
        activeDisplayWatcher?.check()
    }

    /// The left-press pipeline: control-item context menu, app menu
    /// click-through, then show-on-click and smart rehide.
    ///
    /// Returning early only skips the rest of this pipeline, the shared
    /// bookkeeping in receiveMouseDown(_:) still runs afterwards.
    func receiveLeftMouseDown(_ event: NSEvent, appState: AppState, screen: NSScreen) {
        // A menu armed by an earlier press whose release never arrived must
        // not fire on this click's release.
        pendingControlItemContextMenu = nil
        recordControlItemPressModifiers(event, appState: appState)
        notePressForItemDrag(event, appState: appState)
        let clickLocation = NSEvent.mouseLocation
        if
            event.modifierFlags.contains(.control),
            armControlItemContextMenu(appState: appState, clickLocation: clickLocation)
        {
            return
        }
        // A click on the app menu area belongs to the app menu, so it must not
        // trigger show-on-click or smart rehide.
        guard !handleApplicationMenuClickThrough(appState: appState, screen: screen) else {
            return
        }
        handleShowOnClick(
            appState: appState,
            screen: screen,
            clickLocation: clickLocation,
            modifierFlags: event.modifierFlags
        )
        handleSmartRehide(with: event, appState: appState, screen: screen)
    }

    /// The right-press pipeline: the control item claims the press first, and
    /// only otherwise does the empty-space context menu get a chance.
    func receiveRightMouseDown(_ event: NSEvent, appState: AppState, screen: NSScreen) {
        pendingControlItemContextMenu = nil
        let clickLocation = NSEvent.mouseLocation
        guard !armControlItemContextMenu(appState: appState, clickLocation: clickLocation) else {
            return
        }
        handleSecondaryContextMenu(appState: appState, screen: screen, clickLocation: clickLocation, modifierFlags: event.modifierFlags)
    }
}
