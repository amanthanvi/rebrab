//
//  WidgetItemPublisher.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI

/// Gives each widget its own status item in the menu bar, named by the widget's fixed identifier
/// so Layout, profiles and triggers treat it as an ordinary item and a rename never moves it.
@MainActor
final class WidgetItemPublisher: NSObject, WidgetItemPublishing {
    static let shared = WidgetItemPublisher()

    private final class Entry {
        let item: NSStatusItem
        var widget: WidgetDefinition
        var presentation = WidgetPresentation()
        var renderedParts: [WidgetPart]?
        var renderedDark: Bool?
        var menu: [MenuLine]?
        var observation: NSKeyValueObservation?

        init(item: NSStatusItem, widget: WidgetDefinition) {
            self.item = item
            self.widget = widget
        }
    }

    private var entries: [UUID: Entry] = [:]
    /// Thaw's choice to hide this module's items, which outlives every presentation after it.
    var isHiddenByThaw = false {
        didSet {
            guard oldValue != isHiddenByThaw else { return }
            for entry in entries.values { applyVisibility(entry) }
        }
    }

    func apply(_ presentation: WidgetPresentation, for widget: WidgetDefinition) {
        let entry = entries[widget.id] ?? makeEntry(for: widget)
        entry.widget = widget
        entry.presentation = presentation
        if let button = entry.item.button {
            // A new image makes AppKit snapshot the item again, so it is set only when the picture changes.
            let dark = Self.isDark(button)
            if presentation.isVisible, entry.renderedParts != presentation.parts || (entry.renderedDark != dark && Self.hasColor(presentation)) {
                button.image = Self.image(for: presentation.parts, darkMenuBar: dark)
                entry.renderedParts = presentation.parts
                entry.renderedDark = dark
            }
            Self.describe(button, widget: widget, presentation: presentation)
        }
        applyVisibility(entry)
    }

    func remove(widget: WidgetDefinition, permanently: Bool) {
        if let entry = entries.removeValue(forKey: widget.id) {
            entry.observation = nil
            NSStatusBar.system.removeStatusItem(entry.item)
        }
        if permanently {
            WidgetItemIdentity.deleteDefaults(for: widget, in: .standard)
        } else {
            WidgetItemIdentity.resetDefaultsAfterRemoval(for: widget, in: .standard)
        }
    }

    private func makeEntry(for widget: WidgetDefinition) -> Entry {
        // The system reads AppKit's saved visibility the moment an item is registered, and a saved
        // "not visible" can't be repaired afterwards, so it is set right before.
        WidgetItemIdentity.prepareDefaults(for: widget, in: .standard)
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = widget.itemIdentifier
        item.behavior = []
        item.button?.imagePosition = .imageOnly
        item.button?.imageScaling = .scaleProportionallyDown
        // Layout, profiles and triggers know the item by what Accessibility says, since it doesn't
        // surface the autosave name, so the identifier is in place before the next line runs.
        if let button = item.button {
            WidgetItemIdentity.name(button, for: widget)
        }
        WidgetItemIdentity.titleWindow(of: item, as: widget.itemIdentifier)
        let entry = Entry(item: item, widget: widget)
        let id = widget.id
        entry.observation = item.button?.observe(\.effectiveAppearance) { [weak self] button, _ in
            MainActor.assumeIsolated {
                guard let self, let entry = self.entries[id] else { return }
                self.appearanceChanged(of: button, entry: entry)
            }
        }
        entries[widget.id] = entry
        return entry
    }

    /// Whether the item's menu has to be built again: its entries changed, it has none, or the widget was
    /// renamed (the menu is titled with the widget's name, and a widget without a menu shows its name as the entry).
    static func needsNewMenu(shown: [MenuLine]?, wanted: [MenuLine], menuTitle: String?, widgetTitle: String) -> Bool {
        shown != wanted || menuTitle != widgetTitle
    }

    /// How an item looks and behaves for a widget that is shown or has nothing to show.
    struct Appearance: Equatable {
        var length: CGFloat
        var alpha: CGFloat
        var isEnabled: Bool
        var hasMenu: Bool
    }

    /// An item with nothing to show keeps its place and identity but takes no room, draws nothing, can't
    /// be clicked and has no menu to open or to read out.
    static func appearance(isShown: Bool) -> Appearance {
        Appearance(length: length(isShown: isShown), alpha: isShown ? 1 : 0, isEnabled: isShown, hasMenu: isShown)
    }

    private func applyVisibility(_ entry: Entry) {
        let shown = Self.shows(isVisible: entry.presentation.isVisible, hiddenByThaw: isHiddenByThaw)
        let appearance = Self.appearance(isShown: shown)
        if entry.item.length != appearance.length {
            entry.item.length = appearance.length
        }
        entry.item.button?.alphaValue = appearance.alpha
        entry.item.button?.isEnabled = appearance.isEnabled
        if !appearance.hasMenu {
            entry.item.menu = nil
            entry.menu = nil
        } else if Self.needsNewMenu(
            shown: entry.menu, wanted: entry.presentation.menu, menuTitle: entry.item.menu?.title, widgetTitle: entry.widget.title
        ) {
            entry.item.menu = makeMenu(for: entry.widget, presentation: entry.presentation)
            entry.menu = entry.presentation.menu
        }
    }

    static func length(isShown: Bool) -> CGFloat {
        isShown ? NSStatusItem.variableLength : 0
    }

    static func shows(isVisible: Bool, hiddenByThaw: Bool) -> Bool {
        isVisible && !hiddenByThaw
    }

    /// A coloured picture is drawn in the bar's own ink, so it is redrawn when the bar turns light or dark.
    private func appearanceChanged(of button: NSStatusBarButton, entry: Entry) {
        let dark = Self.isDark(button)
        // A hidden or ink-less item isn't redrawn, and keeps the ink it was drawn in, so it is redrawn when it shows.
        guard dark != entry.renderedDark, entry.presentation.isVisible, Self.hasColor(entry.presentation) else { return }
        entry.renderedDark = dark
        button.image = Self.image(for: entry.presentation.parts, darkMenuBar: dark)
    }

    static func isDark(_ button: NSButton) -> Bool {
        button.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    /// Whether the picture holds colour (an emoji or an item's image), which a template can't carry.
    static func hasColor(_ presentation: WidgetPresentation) -> Bool {
        presentation.parts.contains {
            switch $0 {
            case .emoji, .image: true
            case .symbol, .text, .graph: false
            }
        }
    }

    /// Describes the readings to VoiceOver and the tooltip. The name stays as made.
    static func describe(_ button: NSButton, widget: WidgetDefinition, presentation: WidgetPresentation) {
        WidgetItemIdentity.name(button, for: widget)
        let spoken = presentation.spokenText
        let description = spoken.isEmpty ? widget.title : "\(widget.title) · \(spoken)"
        guard button.toolTip != description else { return }
        button.setAccessibilityLabel(description)
        button.toolTip = description
    }

    private func makeMenu(for widget: WidgetDefinition, presentation: WidgetPresentation) -> NSMenu {
        let menu = NSMenu(title: widget.title)
        menu.autoenablesItems = false
        for line in presentation.menu {
            let item = NSMenuItem(title: line.title, action: nil, keyEquivalent: "")
            if let action = line.action {
                item.action = #selector(runAction(_:))
                item.target = self
                item.representedObject = ActionBox(action)
            } else {
                item.isEnabled = false
            }
            menu.addItem(item)
        }
        if presentation.menu.isEmpty {
            let item = NSMenuItem(title: widget.title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        return menu
    }

    private final class ActionBox: NSObject {
        let action: WidgetAction
        init(_ action: WidgetAction) { self.action = action }
    }

    @objc private func runAction(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? ActionBox else { return }
        WidgetActionRunner.run(box.action)
    }

    // MARK: Drawing

    /// A template that follows the menu bar, or in the bar's own ink once it holds colour.
    static func image(for parts: [WidgetPart], darkMenuBar: Bool) -> NSImage {
        let colored = parts.contains {
            switch $0 {
            case .emoji, .image: true
            case .symbol, .text, .graph: false
            }
        }
        let content = WidgetItemContent(parts: parts)
            .environment(\.colorScheme, colored && darkMenuBar ? .dark : .light)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        renderer.isOpaque = false
        let image = renderer.nsImage ?? NSImage()
        image.isTemplate = !colored
        return image
    }
}

/// What a widget's item draws, left to right, 22 points tall like the menu bar's own items.
struct WidgetItemContent: View {
    let parts: [WidgetPart]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                view(for: part)
            }
        }
        .padding(.horizontal, 4)
        .frame(height: 22)
        .fixedSize()
    }

    @ViewBuilder
    private func view(for part: WidgetPart) -> some View {
        switch part {
        case let .symbol(name):
            Image(systemName: name).font(.system(size: 14))
        case let .emoji(emoji):
            Text(emoji).font(.system(size: 14))
        case let .text(text):
            // The evaluator already cut the text to WidgetText.titleLimit characters; wide characters are
            // held to the same room here.
            Text(text).font(.system(size: 12).monospacedDigit()).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: WidgetText.titleMaxWidth)
        case let .image(data):
            if let image = NSImage(data: data) {
                Image(nsImage: image).resizable().scaledToFit().frame(height: 16)
            }
        case let .graph(points):
            WidgetGraph(points: points).frame(width: 36, height: 14)
        }
    }
}

/// The widget's graph: a line over its recent readings, oldest on the left.
struct WidgetGraph: View {
    let points: [Double]

    var body: some View {
        Canvas { context, size in
            guard !points.isEmpty else { return }
            let step = points.count > 1 ? size.width / CGFloat(points.count - 1) : 0
            var line = Path()
            for (index, point) in points.enumerated() {
                let position = CGPoint(x: CGFloat(index) * step, y: size.height * (1 - CGFloat(point)))
                if index == 0 { line.move(to: position) } else { line.addLine(to: position) }
            }
            var area = line
            area.addLine(to: CGPoint(x: CGFloat(points.count - 1) * step, y: size.height))
            area.addLine(to: CGPoint(x: 0, y: size.height))
            area.closeSubpath()
            context.fill(area, with: .color(.primary.opacity(0.3)))
            context.stroke(line, with: .color(.primary), lineWidth: 1.2)
        }
    }
}
