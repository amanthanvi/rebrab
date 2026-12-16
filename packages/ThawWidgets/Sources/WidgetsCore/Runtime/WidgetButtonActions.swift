//
//  WidgetButtonActions.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

/// One status item. AppKit automatically opens an attached menu on *every* click.
/// Detach it only while a direct action is available, keeping the menu for secondary clicks.
@MainActor
final class WidgetButtonActions: NSObject {
    private var menu: NSMenu?
    private weak var trackingMenu: NSMenu?
    private var lines: [MenuLine]?
    private var primary: MenuLine?
    private var previousEvents: NSEvent.EventTypeMask?
    private let run: @MainActor (WidgetAction, ActionRunner.Source) -> Void
    private let show: (NSMenu, NSButton) -> Void

    init(
        run: @escaping @MainActor (WidgetAction, ActionRunner.Source) -> Void = WidgetActionRunner.run,
        show: @escaping (NSMenu, NSButton) -> Void = { menu, button in
            let bottom = button.isFlipped ? button.bounds.maxY : button.bounds.minY
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bottom), in: button)
        }
    ) {
        self.run = run
        self.show = show
    }

    func update(_ button: NSButton, title: String, presentation: WidgetPresentation, attach: (NSMenu?) -> Void) {
        let rebuild = WidgetItemPublisher.needsNewMenu(shown: lines, wanted: presentation.menu, menuTitle: menu?.title, widgetTitle: title)
        guard rebuild || primary != presentation.primary else { return }
        if rebuild {
            lines = presentation.menu
            menu = makeMenu(title: title, lines: presentation.menu)
        }
        primary = presentation.primary
        guard let primary else {
            detachAction(button)
            attach(menu)
            return
        }
        if previousEvents == nil {
            attach(nil)
            let mask = button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            previousEvents = NSEvent.EventTypeMask(rawValue: UInt64(truncatingIfNeeded: mask))
            button.target = self
            button.action = #selector(clicked(_:))
            button.setAccessibilityCustomActions([
                NSAccessibilityCustomAction(name: String(localized: "Show menu")) { [weak self, weak button] in
                    guard let button else { return false }
                    return self?.showMenu(button) == true
                },
            ])
        }
        button.setAccessibilityHelp(String(localized: "Click to run “\(primary.title)”. Control-click to show the menu."))
    }

    func clear(_ button: NSButton?) {
        trackingMenu?.cancelTracking()
        if let button { detachAction(button) }
        primary = nil
        menu = nil
        lines = nil
    }

    private func detachAction(_ button: NSButton) {
        guard let previousEvents else { return }
        button.sendAction(on: previousEvents)
        self.previousEvents = nil
        button.target = nil
        button.action = nil
        button.setAccessibilityHelp(nil)
        button.setAccessibilityCustomActions(nil)
    }

    @objc private func clicked(_ button: NSButton) {
        let event = NSApp?.currentEvent
        press(button, event: event?.type, flags: event?.modifierFlags ?? [])
    }

    func press(_ button: NSButton, event: NSEvent.EventType?, flags: NSEvent.ModifierFlags) {
        guard button.isEnabled, let action = primary?.action else { return }
        // The host presses an item with an open menu once more to close it.
        if let trackingMenu {
            trackingMenu.cancelTracking()
            return
        }
        if event == .rightMouseUp || event == .rightMouseDown || flags.contains(.control) {
            _ = showMenu(button)
        } else {
            run(action, .primaryClick)
        }
    }

    private func showMenu(_ button: NSButton) -> Bool {
        guard button.isEnabled, primary != nil, trackingMenu == nil, let menu else { return false }
        trackingMenu = menu
        defer { trackingMenu = nil }
        show(menu, button)
        return true
    }

    private func makeMenu(title: String, lines: [MenuLine]) -> NSMenu {
        let menu = NSMenu(title: title)
        menu.autoenablesItems = false
        for line in lines {
            let item = NSMenuItem(title: line.title, action: nil, keyEquivalent: "")
            if line.action != nil {
                item.action = #selector(runAction(_:))
                item.target = self
                item.representedObject = line
            } else {
                item.isEnabled = false
            }
            menu.addItem(item)
        }
        if lines.isEmpty {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        return menu
    }

    @objc private func runAction(_ sender: NSMenuItem) {
        // The readings may have changed while AppKit tracked the menu. A renamed line can still run,
        // but a hidden or replaced action must not.
        guard let line = sender.representedObject as? MenuLine, let action = line.action,
              lines?.contains(where: { $0.entryID == line.entryID && $0.action == action }) == true else { return }
        run(action, .menu)
    }
}
