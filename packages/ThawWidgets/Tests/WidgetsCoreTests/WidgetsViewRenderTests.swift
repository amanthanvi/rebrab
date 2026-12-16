//
//  WidgetsViewRenderTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import Testing
import ThawModuleTestSupport
@testable import WidgetsCore

/// The icon builder draws in both reading modes, offscreen, against scratch settings.
@MainActor
@Suite("Widgets builder rendering")
struct WidgetsViewRenderTests {
    private let suites = ScratchSuites(prefix: "WidgetsViewRenderTests")

    private func draw(live: Bool) throws {
        let defaults = try #require(suites.make())
        defaults.set(live, forKey: WidgetKeys.live)
        let host = NSHostingView(rootView: IconBuilderView().defaultAppStorage(defaults))
        host.frame = CGRect(x: 0, y: 0, width: 520, height: 1400)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        #expect(bitmap.pixelsWide > 0)
    }

    @Test("The builder draws with live readings and with sample readings")
    func drawsBothModes() throws {
        try draw(live: true)
        try draw(live: false)
    }

    @Test("The widgets tab and the editor draw, with every kind of step in a widget")
    func drawsEditor() throws {
        var widget = WidgetDefinition(title: "Everything")
        for kind in NodeKind.sourceChoices + NodeKind.logicChoices + NodeKind.outputChoices {
            widget = widget.addingNode(kind).widget
        }
        let engine = WidgetEngine()
        for view in [AnyView(WidgetsView()), AnyView(WidgetEditorView(widget: widget, engine: engine) {})] {
            let host = NSHostingView(rootView: view)
            host.frame = CGRect(x: 0, y: 0, width: 520, height: 3000)
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            #expect(bitmap.pixelsWide > 0)
        }
    }

    @Test("A widget's item draws every kind of part into an image of the menu bar's height")
    func drawsItem() {
        let parts: [WidgetPart] = [.symbol("bolt.fill"), .text("Wi-Fi off"), .graph([0, 0.5, 1]), .emoji("🌧")]
        let image = WidgetItemPublisher.image(for: parts, darkMenuBar: false)
        #expect(image.size.height == 22)
        #expect(image.size.width > 40)
        #expect(!image.isTemplate)
        #expect(WidgetItemPublisher.image(for: [.text("x")], darkMenuBar: true).isTemplate)
        #expect(WidgetItemPublisher.image(for: [.text("42%")], darkMenuBar: true).isTemplate)
        #expect(!WidgetItemPublisher.image(for: [.text("☀️ 19°C")], darkMenuBar: false).isTemplate)
        #expect(!WidgetItemPublisher.image(for: [.text("🌙 72°F")], darkMenuBar: true).isTemplate)
    }
}

@MainActor
@Suite("A widget's item is named so Layout, profiles and triggers can tell widgets apart")
struct WidgetItemIdentityTests {
    private let suites = ScratchSuites(prefix: "WidgetItemIdentityTests")

    @Test("The button carries the widget's fixed identifier and its own name, whatever it reads")
    func buttonIsNamed() {
        let widget = WidgetDefinition(title: "Memory graph")
        let button = NSButton()
        WidgetItemPublisher.describe(button, widget: widget, presentation: WidgetPresentation(parts: [.text("52%")], spokenParts: ["52%"]))
        #expect(button.accessibilityIdentifier() == "Rebrab.Widget.\(widget.id.uuidString)")
        #expect(button.accessibilityTitle() == "Memory graph")
        #expect(button.accessibilityLabel() == "Memory graph · 52%")
        // A reading never renames the item; a rename changes its title and not its identifier.
        var renamed = widget
        renamed.title = "RAM"
        WidgetItemPublisher.describe(button, widget: renamed, presentation: WidgetPresentation(parts: [.text("53%")], spokenParts: ["53%"]))
        #expect(button.accessibilityIdentifier() == widget.itemIdentifier)
        #expect(button.accessibilityTitle() == "RAM")
    }

    @Test("Two widgets get two identifiers")
    func identifiersDiffer() {
        let first = NSButton()
        let second = NSButton()
        WidgetItemIdentity.name(first, for: WidgetDefinition(title: "A"))
        WidgetItemIdentity.name(second, for: WidgetDefinition(title: "B"))
        #expect(first.accessibilityIdentifier() != second.accessibilityIdentifier())
    }

    @Test("An item is published as visible before it is registered, and a saved choice is kept")
    func seedsVisibility() throws {
        let defaults = try #require(suites.make())
        let widget = WidgetDefinition(title: "A")
        let keys = ["NSStatusItem Visible \(widget.itemIdentifier)", "NSStatusItem VisibleCC \(widget.itemIdentifier)"]
        WidgetItemIdentity.prepareDefaults(for: widget, in: defaults)
        #expect(keys.allSatisfy { defaults.bool(forKey: $0) })
        defaults.set(false, forKey: keys[1])
        WidgetItemIdentity.prepareDefaults(for: widget, in: defaults)
        #expect(defaults.bool(forKey: keys[1]) == false)
    }

    @Test("Removing an item leaves it saved as not visible; that is put right so enabling it again publishes it")
    func removalIsUndone() throws {
        let defaults = try #require(suites.make())
        let widget = WidgetDefinition(title: "A")
        let key = "NSStatusItem VisibleCC \(widget.itemIdentifier)"
        defaults.set(false, forKey: key)
        WidgetItemIdentity.resetDefaultsAfterRemoval(for: widget, in: defaults)
        #expect(defaults.bool(forKey: key))
    }

    @Test("A widget with nothing to show keeps its item at no width instead of switching it off")
    func hiddenKeepsItem() {
        #expect(WidgetItemPublisher.length(isShown: false) == 0)
        #expect(WidgetItemPublisher.length(isShown: true) == NSStatusItem.variableLength)
        #expect(WidgetItemPublisher.shows(isVisible: true, hiddenByThaw: false))
        #expect(!WidgetItemPublisher.shows(isVisible: true, hiddenByThaw: true))
        #expect(!WidgetItemPublisher.shows(isVisible: false, hiddenByThaw: false))
    }

    @Test("Deleting a widget for good forgets the visibility and place the system saved for its item")
    func deleteForgets() throws {
        let defaults = try #require(suites.make())
        let widget = WidgetDefinition(title: "A")
        let name = widget.itemIdentifier
        for key in ["Visible", "VisibleCC", "Preferred Position"] {
            defaults.set(true, forKey: "NSStatusItem \(key) \(name)")
        }
        defaults.set(true, forKey: "NSStatusItem VisibleCC Rebrab.Widget.other")
        WidgetItemIdentity.deleteDefaults(for: widget, in: defaults)
        for key in ["Visible", "VisibleCC", "Preferred Position"] {
            #expect(defaults.object(forKey: "NSStatusItem \(key) \(name)") == nil)
        }
        #expect(defaults.object(forKey: "NSStatusItem VisibleCC Rebrab.Widget.other") != nil)
    }

    @Test("A widget with nothing to show can't be clicked, draws nothing and has no menu")
    func hiddenItemAppearance() {
        let off = WidgetItemPublisher.appearance(isShown: false)
        #expect(off == .init(length: 0, alpha: 0, isEnabled: false, hasMenu: false))
        let on = WidgetItemPublisher.appearance(isShown: true)
        #expect(on == .init(length: NSStatusItem.variableLength, alpha: 1, isEnabled: true, hasMenu: true))
    }

    @Test("The item's window is titled with the identifier, asked again until the window exists")
    func windowIsTitled() async throws {
        let window = NSWindow()
        var asked = 0
        WidgetItemIdentity.titleWindow(as: "Rebrab.Widget.X", attemptsLeft: 5, delay: .milliseconds(10)) {
            asked += 1
            return asked >= 3 ? window : nil
        }
        #expect(window.title.isEmpty)
        for _ in 0 ..< 150 where window.title.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(window.title == "Rebrab.Widget.X")
        #expect(asked == 3)
    }

    @Test("Giving up on a window that never appears stops asking")
    func windowNeverComes() async throws {
        var asked = 0
        WidgetItemIdentity.titleWindow(as: "x", attemptsLeft: 2, delay: .milliseconds(5)) {
            asked += 1
            return nil
        }
        for _ in 0 ..< 150 where asked < 3 {
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(asked == 3)
    }

    @Test("An item removed before its window appears stops the asking")
    func removedItemStopsAsking() async throws {
        var asked = 0
        // Match the publisher's weak capture without creating a live status item.
        var item: NSObject? = NSObject()
        WidgetItemIdentity.titleWindow(as: "x", attemptsLeft: 20, delay: .milliseconds(5), isGone: { [weak item] in item == nil }) {
            asked += 1
            return nil
        }
        #expect(asked == 1)
        item = nil
        try await Task.sleep(for: .milliseconds(150))
        #expect(asked <= 2)
    }

    @Test("A rename or a change of entries builds the item's menu again; nothing else does")
    func menuRebuild() {
        let line = MenuLine(title: "Open", action: nil)
        #expect(!WidgetItemPublisher.needsNewMenu(shown: [line], wanted: [line], menuTitle: "A", widgetTitle: "A"))
        #expect(WidgetItemPublisher.needsNewMenu(shown: [line], wanted: [line], menuTitle: "A", widgetTitle: "B"))
        #expect(WidgetItemPublisher.needsNewMenu(shown: [line], wanted: [], menuTitle: "A", widgetTitle: "A"))
        #expect(WidgetItemPublisher.needsNewMenu(shown: nil, wanted: [line], menuTitle: nil, widgetTitle: "A"))
    }
}
