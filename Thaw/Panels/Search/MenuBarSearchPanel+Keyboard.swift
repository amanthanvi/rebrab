//
//  MenuBarSearchPanel+Keyboard.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import ThawUI

extension MenuBarSearchPanel {
    /// The handler's answer, nil for a key it took, or the event itself once the panel is gone.
    static func monitoredKey(_ event: NSEvent, panel: MenuBarSearchPanel?) -> NSEvent? {
        guard let panel else { return event }
        if event.type == .flagsChanged {
            // Not a key: the footer follows the modifiers, so it says what Return would do.
            panel.model.returnActivation = SearchActivation(returnKeyModifiers: Modifiers(nsEventFlags: event.modifierFlags)) ?? .click
            return event
        }
        return panel.handleKeyDown(event)
    }

    /// Whether a result row shows. Compact collapsed to its field shows none, so keys that act on the
    /// highlighted row pass through.
    var showsAResultRow: Bool {
        model.notchScope != nil || model.renameSession != nil || !presentation.isCollapsed(query: model.searchText)
    }

    /// Whether an input method, such as Japanese or Chinese, is composing in the field. Its composition
    /// owns Return, the arrows and Escape, so every key passes through until it ends.
    var isComposingText: Bool {
        (firstResponder as? NSTextView)?.hasMarkedText() ?? false
    }

    /// Whether the keys drive the list: the list never takes focus, so the query field holds it
    /// while a row is highlighted.
    private var keyboardIsOnTheList: Bool {
        firstResponder === self || (firstResponder as? NSTextView)?.isFieldEditor == true
    }

    /// Decode once. Only a key that acts on a row needs to catch up with edits that
    /// SwiftUI hasn't delivered to the list yet. Ordinary typing stays with the field.
    func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        guard event.window === self, !isComposingText else { return event }
        let key = KeyCode(rawValue: Int(event.keyCode))
        let modifiers = Modifiers(nsEventFlags: event.modifierFlags)
        if modifiers == .command, key == .comma {
            close()
            appState?.activate(withPolicy: appState?.userWindowActivationPolicy)
            appState?.openWindow(.settings)
            return nil
        }
        guard showsAResultRow else { return event }
        // A rename field keeps all its keys. Consume a repeated ⌘E so the editor doesn't beep.
        guard model.renameSession == nil else { return modifiers == .command && key == .e ? nil : event }
        if handleClipboardEdit(key, modifiers: modifiers, repeated: event.isARepeat) { return nil }
        guard let action = RowAction(key, modifiers) else { return event }
        if case .open = action, event.isARepeat { return nil }
        guard prepareForRowAction() else { return nil }
        if action.passesThroughWithoutItem, selectedItem == nil { return event }
        return perform(action) ? nil : event
    }

    /// Like Tab, the footer follows the latest edit. The button also wraps at the last group.
    func jumpToNextSection() {
        guard showsAResultRow, model.renameSession == nil, prepareForRowAction() else { return }
        _ = jumpSection(by: 1, wraps: true)
    }

    private func jumpSection(by step: Int, wraps: Bool) -> Bool {
        guard model.moveSelection(toSectionFromCurrentBy: step, wraps: wraps, allowing: canSelect) else { return false }
        announceSelection()
        return true
    }

    /// A stopped provider ends its scope. Never pass that action on to the menu bar list.
    private func prepareForRowAction() -> Bool {
        if appState?.navigationState.isSearchPresented == true, !canRunCommands {
            leaveNotchScope()
            return false
        }
        guard model.needsQueryRefresh || !model.notchScopes.isAvailable else { return true }
        let scope = model.notchScope
        relistResults()
        return model.notchScope == scope
    }

    private enum RowAction {
        case move(Int)
        case jump(Int)
        case open(SearchActivation)
        case rename
        case actions
        case layout
        case assign(Int)

        var passesThroughWithoutItem: Bool {
            switch self {
            case .actions, .layout, .assign: true
            case .move, .jump, .open, .rename: false
            }
        }

        init?(_ key: KeyCode, _ modifiers: Modifiers) {
            if modifiers.isEmpty, let delta = LauncherListStep.delta(for: key) {
                self = .move(delta)
            } else if key == .tab, modifiers.isEmpty || modifiers == .shift {
                self = .jump(modifiers == .shift ? -1 : 1)
            } else if key == .returnKey || key == .keypadEnter, let activation = SearchActivation(returnKeyModifiers: modifiers) {
                self = .open(activation)
            } else if modifiers == .command {
                switch key {
                case .e: self = .rename
                case .k: self = .actions
                case .l: self = .layout
                default:
                    guard let index = [KeyCode.one, .two, .three].firstIndex(of: key) else { return nil }
                    self = .assign(index)
                }
            } else {
                return nil
            }
        }
    }

    private func perform(_ action: RowAction) -> Bool {
        switch action {
        case let .move(delta):
            if model.moveSelection(by: delta, allowing: canSelect) { announceSelection() }
        case let .jump(step):
            // Tab at either end, in a single group or from a button moves focus as usual.
            return keyboardIsOnTheList && jumpSection(by: step, wraps: false)
        case let .open(activation):
            return openSelection(as: activation)
        case .rename:
            beginRenamingSelection()
        case .actions:
            presentItemActions()
        case .layout:
            guard let appState else { return false }
            close()
            MenuBarSearchItemActions.openSettings(appState: appState)
        case let .assign(index):
            moveSelection(toDestinationAt: index)
        }
        return true
    }

    private func handleClipboardEdit(_ key: KeyCode, modifiers: Modifiers, repeated: Bool) -> Bool {
        let pin = key == .p && modifiers == .command
        let delete = key == .delete && modifiers == [.command, .shift]
        guard pin || delete, model.notchScopes.clipboardProvider != nil, let selection = model.selection else { return false }
        if !repeated, keyboardIsOnTheList, prepareForRowAction() {
            editClipboardResult(for: selection, change: pin ? .togglePin : .delete)
        }
        return true
    }

    private func openSelection(as activation: SearchActivation) -> Bool {
        if model.notchScopes.requiresExplicitSearch {
            if activation == .click, model.notchScopes.awaitsSubmission || model.notchScopes.actionFailed {
                submitNotchSearch()
            } else if model.notchScopes.clipboardProvider != nil, let selection = model.selection {
                // Return on a focused footer control belongs to that control.
                guard keyboardIsOnTheList else { return false }
                if activation == .click { pasteClipboardResult(for: selection) }
                if activation == .rightClick { performExplicitAction(for: selection) }
            }
            return true
        }
        guard let result = model.selectedResult else { return false }
        activate(result, as: activation)
        return true
    }

    /// Refocusing a field selects its text, so typing would replace the query.
    /// Matched on the outer call: the inner one comes before the selection.
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let accepted = super.makeFirstResponder(responder)
        if accepted, placesQueryCaretAtEnd, responder is NSTextField, let editor = firstResponder as? NSTextView, editor.isFieldEditor {
            placesQueryCaretAtEnd = false
            editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        }
        return accepted
    }
}
