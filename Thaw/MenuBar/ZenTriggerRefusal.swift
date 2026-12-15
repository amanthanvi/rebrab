//
//  ZenTriggerRefusal.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel

/// What a trigger any process can send may do during Zen Mode (MB-REV-016): a `rebrab://` action link, a Control
/// Center command or a Shortcuts action. None may show what is hidden, or list it; each may still hide or close.
///
/// The hotkeys, Rebrab's icon, Search opened at the Mac and the Rebrab Bar are the person's own asks and aren't here.
/// The refusal sits at each trigger's entry, never in HotkeyAction, which the hotkeys share. Swapping is refused in
/// MenuBarManager.requestSwap for every caller, the `toggle-swap` link and the Toggle Swap action included. A plain
/// `reveal-item` or `reveal-section` link, and a `search` link with text, are refused before their sender is asked
/// (SettingsURIHandler.refusal).
enum ZenTrigger: Equatable {
    /// A `rebrab://` action link, which any sender may open.
    case link(SettingsURIAction)
    /// A Control Center control's command.
    case controlCenter(ControlCommandObserver.Command)
    /// A Shortcuts action.
    case intent(ZenIntent)
}

/// The Shortcuts actions that could show what is hidden.
enum ZenIntent: Equatable, CaseIterable {
    case toggleHidden
    case toggleAlwaysHidden
    /// Reveal Hidden Menu Bar Section, the snippet's button.
    case revealHiddenSection
    /// Reveal Menu Bar Item, the snippet's row button.
    case revealItem
    /// Open Menu Bar Item, for an item that isn't in Visible.
    case openItem
    /// Show Hidden Menu Bar Items: the snippet lists Hidden's names and pictures.
    case showHiddenItems
}

enum ZenTriggerRefusal {
    /// Whether Zen Mode refuses trigger. wouldOpen says whether it would show or list something now: a toggle whose
    /// section is hidden, Search or Layout while closed, an item outside Visible. A trigger that would only hide or
    /// close is never refused.
    static func refuses(_ trigger: ZenTrigger, wouldOpen: Bool) -> Bool {
        wouldOpen && canShowHidden(trigger)
    }

    /// Whether the trigger can show or list hidden items at all.
    static func canShowHidden(_ trigger: ZenTrigger) -> Bool {
        switch trigger {
        case let .link(action):
            switch action {
            case .toggleHidden, .toggleAlwaysHidden, .search, .toggleLayoutEditor: true
            // Swap is requestSwap's; menus, Zen itself, Settings and hints (shown sections only) show nothing hidden.
            case .toggleSwap, .toggleApplicationMenus, .toggleZenMode, .openSettings, .itemHints: false
            }
        case let .controlCenter(command):
            switch command {
            case .toggleHidden: true
            case .toggleZen: false
            }
        case .intent:
            true
        }
    }
}

extension ZenTriggerRefusal {
    /// Whether a link action would show or list something now, read from the app's state.
    @MainActor
    static func linkWouldOpen(_ action: SettingsURIAction, appState: AppState) -> Bool {
        let manager = appState.menuBarManager
        switch action {
        case .toggleHidden: return manager.section(withName: .hidden)?.isHidden ?? false
        case .toggleAlwaysHidden: return manager.section(withName: .alwaysHidden)?.isHidden ?? false
        case .search: return manager.searchPanelIfCreated?.isVisible != true
        case .toggleLayoutEditor: return manager.layoutEditorPanelIfCreated?.isShown != true
        case .toggleSwap, .toggleApplicationMenus, .toggleZenMode, .openSettings, .itemHints: return false
        }
    }

    /// Whether an item is on show now, as the section controller says: in Visible and concealed by nothing, macOS's
    /// overflow included. An item that isn't known isn't on show. Not the last scan's Visible list, which can be stale
    /// (MB-REV-016).
    @MainActor
    static func itemIsShown(_ identifier: String, items: [MenuBarItem], controller: any MenuBarSectionControlling) -> Bool {
        guard let item = items.first(where: { $0.uniqueIdentifier == identifier }) else { return false }
        return controller.section(for: item) == .visible && !controller.isEffectivelyConcealed(item)
    }

    /// Whether a trigger is refused now: Zen Mode is on and it would show or list something. Logs the refusal.
    @MainActor
    static func refusesNow(_ trigger: ZenTrigger, wouldOpen: Bool, appState: AppState) -> Bool {
        guard appState.menuBarManager.isZenModeActive, refuses(trigger, wouldOpen: wouldOpen) else { return false }
        log.info("Zen is on: a trigger that would show hidden items shows nothing")
        return true
    }

    private static let log = DiagLog(category: "ZenTriggerRefusal")
}
