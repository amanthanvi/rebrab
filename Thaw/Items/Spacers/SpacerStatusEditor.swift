//
//  SpacerStatusEditor.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import ThawUI

extension MenuBarSpacerManager {
    @objc func spacerClicked(_ sender: NSStatusBarButton) {
        guard let app = itemManager?.appState, let raw = sender.identifier?.rawValue,
              let id = UUID(uuidString: raw), statusButton(for: id) === sender
        else { return }
        let event = NSApp.currentEvent
        let action = SpacerStatusEditor.action(
            event: event?.type,
            flags: event?.modifierFlags ?? [],
            requiresOption: app.settings.layout.requireOptionForSpacerEdit
        )
        switch action {
        case .edit:
            statusEditor.toggle(id, in: app)
        case .context:
            guard let event, let menu = statusEditor.menu(for: id, in: app) else { return }
            NSMenu.popUpContextMenu(menu, with: event, for: sender)
            statusEditor.finished(menu)
        case nil:
            break
        }
    }
}

/// A transient editor belongs to a particular status button. A profile can reuse a
/// descriptor ID, so a menu or a delayed binding must also belong to the current edit.
@MainActor
final class SpacerStatusEditor: NSObject, NSPopoverDelegate {
    enum Action { case edit, context }

    static func action(event: NSEvent.EventType?, flags: NSEvent.ModifierFlags, requiresOption: Bool) -> Action? {
        // An accessibility press can arrive without a mouse event or modifier keys.
        switch event {
        case .leftMouseUp, .rightMouseUp: break
        case .leftMouseDown, .rightMouseDown, .leftMouseDragged, .rightMouseDragged, .mouseCancelled: return nil
        default: return .edit
        }
        guard !flags.contains(.command) else { return nil }
        if event == .rightMouseUp || flags.contains(.control) { return .context }
        return !requiresOption || flags.contains(.option) ? .edit : nil
    }

    private var popover: NSPopover?
    private weak var contextMenu: NSMenu?
    private(set) var active: Edit?

    @MainActor
    final class Edit {
        let id: UUID
        weak var app: AppState?
        weak var anchor: NSStatusBarButton?

        init(_ id: UUID, app: AppState) {
            self.id = id
            self.app = app
            anchor = app.spacerManager.statusButton(for: id)
        }

        var current: MenuBarSpacer? {
            guard let app, let anchor, app.spacerManager.statusEditor.active === self,
                  app.spacerManager.statusButton(for: id) === anchor, app.spacerManager.canEdit,
                  !app.menuBarManager.isZenModeActive, app.menuBarManager.layoutHold == nil,
                  !app.menuBarManager.revealGate.isScreened(MenuBarSpacer.identifier(for: id))
            else { return nil }
            return app.spacerManager.displayedSpacers().first { $0.id == id }
        }
    }

    func close() {
        active = nil
        let old = popover
        popover = nil
        old?.close()
        contextMenu?.cancelTracking()
        contextMenu = nil
    }

    func closeIfUnavailable() {
        if let active, active.current == nil { close() }
    }

    func popoverDidClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover, closed === popover else { return }
        popover = nil
        active = nil
    }

    func finished(_ menu: NSMenu) {
        if contextMenu === menu { close() }
    }

    func menu(for id: UUID, in app: AppState) -> NSMenu? {
        close()
        let edit = Edit(id, app: app)
        active = edit
        guard edit.current != nil else { close(); return nil }
        let menu = NSMenu()
        contextMenu = menu
        menu.addItem(ClosureMenuItem(title: String(localized: "Edit Spacer…")) { [weak self] in
            guard let app = edit.app, edit.current != nil else { return }
            self?.toggle(id, in: app)
        })
        menu.addItem(ClosureMenuItem(title: MenuBarSpacerManager.removeActionName) { [weak self] in
            guard let app = edit.app, edit.current != nil else { return }
            self?.close()
            app.spacerManager.removeSpacer(id: id, undoManager: app.layoutUndo)
        })
        return menu
    }

    func toggle(_ id: UUID, in app: AppState) {
        let dismiss = popover != nil && active?.id == id
        close()
        guard !dismiss else { return }
        let edit = Edit(id, app: app)
        active = edit
        guard let anchor = edit.anchor, anchor.window != nil, edit.current != nil else { close(); return }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        popover.appearance = NSApp.effectiveAppearance
        let controller = NSHostingController(rootView: SpacerPopover(edit: edit))
        controller.sizingOptions = [.preferredContentSize]
        popover.contentViewController = controller
        self.popover = popover
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        if popover.isShown {
            controller.view.window?.makeKey()
        } else {
            close()
        }
    }
}

struct SpacerPopover: View {
    let edit: SpacerStatusEditor.Edit

    var body: some View {
        if let app = edit.app, let spacer = edit.current {
            VStack(alignment: .leading, spacing: ThawSpacing.inset) {
                LayoutSpacerEditor(
                    spacer: spacer,
                    spacerManager: app.spacerManager,
                    undoManager: app.layoutUndo,
                    canChange: { edit.current != nil }
                )
            }
            .frame(width: 360)
            .padding(14)
            .onExitCommand {
                if edit.current != nil { app.spacerManager.statusEditor.close() }
            }
        }
    }
}
