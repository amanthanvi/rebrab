//
//  ControlItemPressTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Testing
@testable import Thaw

/// Rebrab's control items answer an Accessibility press, which has no mouse event, as a plain click.
struct ControlItemPressTests {
    @Test("An Accessibility press, with no event or an unrelated one, is a plain click")
    func accessibilityPressIsAClick() {
        #expect(ControlItem.actionDelivery(eventType: nil, modifierFlags: [], clickCount: 1) == .click(modifierFlags: [], clickCount: 1))
        #expect(ControlItem.actionDelivery(eventType: .keyDown, modifierFlags: .option, clickCount: 3) == .click(modifierFlags: [], clickCount: 1))
    }

    /// Council round 1: after an Option-click, a VoiceOver press on the Hidden divider read the old event and
    /// toggled Always Hidden.
    /// Council round 2, 7: a real click on a divider MenuBarAgent hosts has another window than the button's, and
    /// was read as an AX press, losing its Option flag.
    @Test("A fresh mouse event is the click's own, whatever its window; a stale one isn't")
    func staleEventsAreNotTheClick() {
        #expect(ControlItem.isOwnMouseEvent(type: .leftMouseDown, age: 0.01))
        #expect(ControlItem.isOwnMouseEvent(type: .rightMouseUp, age: 0.2))
        #expect(!ControlItem.isOwnMouseEvent(type: .leftMouseDown, age: 3))
        #expect(!ControlItem.isOwnMouseEvent(type: .keyDown, age: 0.01))
    }

    /// Council round 3, 1: the hosted divider's action never comes with its own mouse event, so every click on it,
    /// Option-click included, was a plain click.
    @Test("With no event of its own, a press recorded on this item in the last half second says what it was")
    func recordedPressesExplainHostedClicks() {
        let option = ControlItemPressRecord.Press(identifier: .hidden, modifierFlags: .option, timestamp: 100, location: CGPoint(x: 1208, y: 16))
        #expect(ControlItemPressRecord.modifiers(option, for: .hidden, now: 100.2) == .option)
        #expect(ControlItemPressRecord.modifiers(option, for: .hidden, now: 100.6) == nil, "stale")
        #expect(ControlItemPressRecord.modifiers(option, for: .alwaysHidden, now: 100.2) == nil, "another item's")
        #expect(ControlItemPressRecord.modifiers(option, for: .hidden, now: 99.9) == nil)
        #expect(ControlItemPressRecord.modifiers(nil, for: .hidden, now: 100) == nil)
        let recorded = ControlItem.actionDelivery(eventType: nil, modifierFlags: [], clickCount: 1, recordedModifiers: .option)
        #expect(recorded == .click(modifierFlags: .option, clickCount: 1))
        // Seen live: the hosted divider's action can come with a flagless mouse-down of its own.
        let forwarded = ControlItem.actionDelivery(eventType: .leftMouseDown, modifierFlags: [], clickCount: 1, recordedModifiers: .option)
        #expect(forwarded == .click(modifierFlags: .option, clickCount: 1))
        // That forwarded mouse-down is this process's own and must not clear the record the real press made.
        // Council round 4, 6: only a flagless mouse-down of this process within 100 ms and 4 pt of the record is
        // MenuBarAgent's forwarded one; any other press replaces the record.
        let forwardedAt = { (pid: Int64?, flags: NSEvent.ModifierFlags, time: TimeInterval, point: CGPoint) in
            ControlItemPressRecord.isForwarded(of: option, sourcePID: pid, ownPID: 4242, modifierFlags: flags, timestamp: time, location: point)
        }
        #expect(forwardedAt(4242, [], 100.02, CGPoint(x: 1208, y: 16)))
        #expect(!forwardedAt(77, [], 100.02, CGPoint(x: 1208, y: 16)), "another process's click")
        #expect(!forwardedAt(nil, [], 100.02, CGPoint(x: 1208, y: 16)))
        #expect(!forwardedAt(4242, .option, 100.02, CGPoint(x: 1208, y: 16)), "a press with modifiers is a new press")
        #expect(!forwardedAt(4242, [], 100.3, CGPoint(x: 1208, y: 16)), "too late")
        #expect(!forwardedAt(4242, [], 100.02, CGPoint(x: 1300, y: 16)), "elsewhere")
        #expect(!ControlItemPressRecord.isForwarded(of: nil, sourcePID: 4242, ownPID: 4242, modifierFlags: [], timestamp: 100, location: .zero))
        // What the divider then does: Always Hidden with the setting on, nothing with it off; no record is a toggle.
        let intent = { (flags: NSEvent.ModifierFlags, alwaysHidden: Bool) in
            ControlItem.primaryActionIntent(identifier: .hidden, modifierFlags: flags, clickCount: 1, usesDoubleClick: false, usesOptionClick: alwaysHidden)
        }
        #expect(intent(.option, true) == .toggleAlwaysHidden)
        #expect(intent(.option, false) == ControlItem.PrimaryActionIntent.none)
        #expect(intent([], true) == .toggleSection)
        // A mouse event in one of Rebrab's own windows (Settings, Layout) isn't the divider's.
        #expect(!ControlItem.isOwnMouseEvent(type: .leftMouseDown, age: 0.01, inOtherWindow: true))
    }

    @Test("A press is on a divider only inside the frame it was drawn at")
    func pressesLandOnTheDividerTheyHit() {
        let divider = MenuBarItem(
            tag: MenuBarItemTag(namespace: .thaw, title: ControlItem.Identifier.hidden.rawValue, instanceIndex: 0),
            windowID: 7, ownerPID: 1, sourcePID: 1, bounds: CGRect(x: 1200, y: 0, width: 16, height: 24), title: nil, isOnScreen: true
        )
        #expect(ControlItemPressRecord.divider(at: CGPoint(x: 1208, y: 10), among: [divider], displays: []) == .hidden)
        #expect(ControlItemPressRecord.divider(at: CGPoint(x: 1208, y: 10), among: [divider], displays: []) != .alwaysHidden)
        #expect(ControlItemPressRecord.divider(at: CGPoint(x: 1230, y: 10), among: [divider], displays: []) == nil)
        // Seen live: the icon's listed frame (1302, 35 wide) takes in the 1 pt divider at 1302; the divider wins.
        let thin = MenuBarItem(
            tag: MenuBarItemTag(namespace: .thaw, title: ControlItem.Identifier.hidden.rawValue, instanceIndex: 0),
            windowID: 8, ownerPID: 1, sourcePID: 1, bounds: CGRect(x: 1302, y: 4.5, width: 1, height: 24), title: nil, isOnScreen: true
        )
        let icon = MenuBarItem(
            tag: MenuBarItemTag(namespace: .thaw, title: ControlItem.Identifier.visible.rawValue, instanceIndex: 0),
            windowID: 9, ownerPID: 1, sourcePID: 1, bounds: CGRect(x: 1302, y: 4.5, width: 35, height: 24), title: nil, isOnScreen: true
        )
        #expect(ControlItemPressRecord.divider(at: CGPoint(x: 1302.5, y: 16), among: [icon, thin], displays: []) == .hidden)
        #expect(ControlItemPressRecord.divider(at: CGPoint(x: 1320, y: 16), among: [icon, thin], displays: []) == nil)
        // A frame reported on the main display is moved onto the display under the pointer.
        let displays = [CGRect(x: 0, y: 0, width: 1728, height: 1117), CGRect(x: 1728, y: 0, width: 1920, height: 1080)]
        let onSecond = ControlItemPressRecord.frame(thin.bounds, onDisplayOf: CGPoint(x: 1728 + 1494.5, y: 16), displays: displays)
        #expect(onSecond.minX > 1728)
    }

    @Test("Mouse deliveries keep their meaning")
    func mouseDeliveriesAreUnchanged() {
        #expect(ControlItem.actionDelivery(eventType: .leftMouseDown, modifierFlags: .option, clickCount: 2) == .click(modifierFlags: .option, clickCount: 2))
        #expect(ControlItem.actionDelivery(eventType: .rightMouseUp, modifierFlags: [], clickCount: 1) == .contextMenu)
    }
}
