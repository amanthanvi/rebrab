//
//  WidgetItemIdentity.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit

/// What names a widget's status item to the system and to Rebrab.
enum WidgetItemIdentity {
    /// Seeds AppKit's saved visibility for the widget's item as published, where nothing is saved. The
    /// system reads it the moment the item is registered. A choice made in System Settings stays.
    static func prepareDefaults(for widget: WidgetDefinition, in defaults: UserDefaults) {
        prepareDefaults(named: widget.itemIdentifier, in: defaults)
    }

    /// The same for an item known only by its name, such as the composite icon.
    static func prepareDefaults(named name: String, in defaults: UserDefaults) {
        for key in keys(named: name) where defaults.object(forKey: key) == nil {
            defaults.set(true, forKey: key)
        }
    }

    /// Puts the saved visibility back after the item was removed. Removing an item saves it as not
    /// visible, and an item saved that way isn't published when it is made again.
    static func resetDefaultsAfterRemoval(for widget: WidgetDefinition, in defaults: UserDefaults) {
        for key in keys(for: widget) {
            defaults.set(true, forKey: key)
        }
    }

    /// Forgets everything the system saved for the item of a widget that was deleted for good: its
    /// visibility and its place in the bar.
    static func deleteDefaults(for widget: WidgetDefinition, in defaults: UserDefaults) {
        for key in keys(for: widget) + ["NSStatusItem Preferred Position \(widget.itemIdentifier)"] {
            defaults.removeObject(forKey: key)
        }
    }

    private static func keys(for widget: WidgetDefinition) -> [String] {
        keys(named: widget.itemIdentifier)
    }

    private static func keys(named name: String) -> [String] {
        ["Visible", "VisibleCC"].map { "NSStatusItem \($0) \(name)" }
    }

    /// Names the item's window by the identifier. Without that title, the item list the menu bar
    /// manager builds tags a new item as a generic "Item-0". The window often appears only after the
    /// item is created, so this is tried again for a while.
    @MainActor
    static func titleWindow(of item: NSStatusItem, as identifier: String) {
        titleWindow(
            as: identifier,
            attemptsLeft: 20,
            delay: .milliseconds(500),
            isGone: { [weak item] in item == nil },
            window: { [weak item] in item?.button?.window }
        )
    }

    /// The same for any source of the window, which is asked again until it has one.
    @MainActor
    static func titleWindow(
        as identifier: String,
        attemptsLeft: Int,
        delay: Duration,
        isGone: @escaping @MainActor () -> Bool = { false },
        window: @escaping @MainActor () -> NSWindow?
    ) {
        // An item removed before its window appeared needs no title.
        guard !isGone() else { return }
        if let found = window() {
            if found.title != identifier { found.title = identifier }
        } else if attemptsLeft > 0 {
            Task { @MainActor in
                try? await Task.sleep(for: delay)
                titleWindow(as: identifier, attemptsLeft: attemptsLeft - 1, delay: delay, isGone: isGone, window: window)
            }
        }
    }

    /// Gives the button the fixed identifier Layout, profiles and triggers key the item on, and the
    /// widget's own name as its title, so Layout shows the name and not a number.
    @MainActor
    static func name(_ button: NSButton, for widget: WidgetDefinition) {
        if button.accessibilityIdentifier() != widget.itemIdentifier {
            button.setAccessibilityIdentifier(widget.itemIdentifier)
        }
        if button.accessibilityTitle() != widget.title {
            button.setAccessibilityTitle(widget.title)
        }
    }
}
