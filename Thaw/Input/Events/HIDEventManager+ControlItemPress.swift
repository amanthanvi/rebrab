//
//  HIDEventManager+ControlItemPress.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// Which control item a mouse-down lands on, so its action, which MenuBarAgent forwards without the event for a
/// hosted divider, can be told an Option-click from a click (ControlItemPressRecord).
extension HIDEventManager {
    /// Records an Option press on whichever control item it lands on (ControlItemPressRecord, and the Thaw icon's own
    /// record), or clears stale records for any other press: the forwarded activation lands after the mouse-up. The
    /// mouse-down MenuBarAgent forwards for the recorded press leaves the records alone (ControlItemPressRecord.isForwarded).
    func recordControlItemPressModifiers(_ event: NSEvent, appState: AppState) {
        let pointer = MouseHelpers.locationCoreGraphics ?? .zero
        guard !ControlItemPressRecord.isForwarded(
            of: ControlItemPressRecord.last,
            sourcePID: event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID),
            modifierFlags: event.modifierFlags,
            timestamp: event.timestamp,
            location: pointer
        ) else { return }
        let pressed = event.modifierFlags.contains(.option) ? controlItemUnderPress(appState: appState) : nil
        ControlItemPressRecord.last = pressed.map {
            ControlItemPressRecord.Press(identifier: $0.identifier, modifierFlags: event.modifierFlags, timestamp: event.timestamp, location: pointer)
        }
        let icon = appState.menuBarManager.section(withName: .visible)?.controlItem
        icon?.recordPrimaryPressModifiers(pressed != nil && pressed === icon ? event.modifierFlags : nil)
    }

    /// Forgets a control-item menu a press armed and the Option press recorded: the monitors are going down.
    func dropControlItemPresses() {
        pendingControlItemContextMenu = nil
        ControlItemPressRecord.last = nil
        unwindMenuBarItemDragForSuspension()
    }

    /// The control item under the pointer: a divider at the frame the last walk listed it at
    /// (ControlItemPressRecord.divider), else the Thaw icon as pressLandsOnControlItem finds it.
    func controlItemUnderPress(appState: AppState) -> ControlItem? {
        let manager = appState.menuBarManager
        if let pointer = MouseHelpers.locationCoreGraphics {
            let drawn = appState.itemManager.onScreenItemSnapshot.items + appState.itemManager.managedItems
            let dividers = [MenuBarSection.Name.hidden, .alwaysHidden].compactMap { manager.section(withName: $0)?.controlItem }
            if let hit = ControlItemPressRecord.divider(at: pointer, among: drawn, displays: BarAxis.liveDisplayBounds()),
               let divider = dividers.first(where: { $0.identifier == hit }) {
                Self.diagLog.debug("Option press on \(hit.rawValue) recorded")
                return divider
            }
        }
        guard let icon = manager.section(withName: .visible)?.controlItem,
              pressLandsOnControlItem(icon, appState: appState, clickLocation: NSEvent.mouseLocation)
        else { return nil }
        return icon
    }
}
