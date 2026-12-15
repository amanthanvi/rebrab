//
//  RevealLockPresentationScope.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

/// The Layout or preview an edit came from, for the reveal lock's move check (MB-SEC-056, wringer 06#8).
///
/// Task-local, as `MoveCapabilityScope` is: a drop, key or menu in a Layout host runs inside its host's ID, and the
/// seat and commit it awaits inherit it, so `RevealGate.allowsMove` counts that host's own Unlock and no other's.
/// `ExplicitLayoutEdit.automaticTask` strips it, and `Task.detached` drops it. The grant is read at the commit, so a
/// host that closed, ran out or was relocked meanwhile moves nothing.
nonisolated enum RevealLockPresentationScope {
    @TaskLocal static var activeID: UUID?
}

extension RevealLockPresentationScope {
    /// The presentation a Layout bar's view sits in: its bar's selection's. Nil outside a Layout bar.
    @MainActor
    static func id(of view: NSView) -> UUID? {
        var current: NSView? = view
        while let candidate = current {
            if let bar = candidate as? LayoutBarScrollView {
                return bar.selection?.presentationID
            }
            current = candidate.superview
        }
        return nil
    }

    /// Runs body as an edit made in the Layout host view sits in; tasks it starts carry that host.
    @MainActor
    static func run<Result>(in view: NSView, _ body: () throws -> Result) rethrows -> Result {
        try $activeID.withValue(id(of: view), operation: body)
    }
}

extension RevealLockPresentationScope {
    /// Shows a tile's menu from view: each item's action runs in view's host, and nothing else does. A menu tracks in a
    /// nested run loop where timers, other events and tasks run too, so it tracks with no host at all, even under a key
    /// that bound one.
    @MainActor
    static func track(_ menu: NSMenu, in view: NSView, _ present: (NSMenu) -> Void) {
        track(menu, for: id(of: view), present)
    }

    @MainActor
    static func track(_ menu: NSMenu, for id: UUID?, _ present: (NSMenu) -> Void) {
        // An item holds its target weakly, so the menu keeps the stand-ins for as long as it lives: a chosen action runs in
        // id whenever AppKit sends it, inside popUp or after it returns.
        objc_setAssociatedObject(menu, &standInsKey, scopeActions(of: menu, to: id), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        $activeID.withValue(nil) { present(menu) }
    }

    /// The key the menu keeps its stand-ins under.
    @MainActor private static var standInsKey: UInt8 = 0

    /// Points each item of menu and its submenus that has a target at a stand-in that runs its action inside id, and
    /// returns the stand-ins for the caller to keep. An item that holds a submenu keeps its own (AppKit's
    /// `submenuAction:`), and only its submenu's items change.
    @MainActor
    static func scopeActions(of menu: NSMenu, to id: UUID?) -> [ScopedMenuAction] {
        menu.items.flatMap { item -> [ScopedMenuAction] in
            if let submenu = item.submenu { return scopeActions(of: submenu, to: id) }
            guard let target = item.target, let action = item.action else { return [] }
            let scoped = ScopedMenuAction(id: id, target: target, action: action)
            item.target = scoped
            item.action = #selector(ScopedMenuAction.run(_:))
            return [scoped]
        }
    }

    /// A menu item's own target and action, run inside a host's ID; it validates as the item's own target does.
    @MainActor
    final class ScopedMenuAction: NSObject, NSMenuItemValidation {
        private let id: UUID?
        private let target: AnyObject
        private let action: Selector

        init(id: UUID?, target: AnyObject, action: Selector) {
            self.id = id
            self.target = target
            self.action = action
        }

        @objc func run(_ sender: NSMenuItem) {
            RevealLockPresentationScope.$activeID.withValue(id) { _ = NSApp.sendAction(action, to: target, from: sender) }
        }

        func validateMenuItem(_ item: NSMenuItem) -> Bool {
            (target as? NSMenuItemValidation)?.validateMenuItem(item) ?? true
        }
    }
}
