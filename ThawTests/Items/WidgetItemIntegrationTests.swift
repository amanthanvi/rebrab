//
//  WidgetItemIntegrationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

@MainActor
@Suite("Widget menu items in Layout and automation", .scratchDefaults)
struct WidgetItemIntegrationTests {
    private var module: String { ThawMenuBarIdentity.bundleIdentifier + ".module.widgets" }

    private func item(identifier: String, title: String, owner: String? = nil) throws -> MenuBarItem {
        let raw = try #require(MenuBarItemAXProvider.rawItem(
            namespace: MenuBarItemAXProvider.namespace(forBundleIdentifier: owner ?? module),
            labels: AXItemLabels(identifier: identifier, accessibilityDescription: "\(title) · 72%", axTitle: title),
            fallbackIndex: 0,
            bounds: CGRect(x: 1100, y: 0, width: 40, height: 22),
            ownerPID: 735
        ).item)
        return try #require(MenuBarItemAXProvider.assemble([raw]).first)
    }

    @Test("A widget keeps its item ID across renames and its current name reaches both item lists")
    func namesAndIdentity() throws {
        let identifier = "Rebrab.Widget.\(UUID().uuidString)"
        let first = try item(identifier: identifier, title: "Graphics")
        #expect(first.uniqueIdentifier == "\(module):\(identifier)")
        #expect(first.displayName == "Graphics")
        #expect(MenuBarItemDisplayName.displayName(for: first) == "Graphics")
        let renamed = try item(identifier: identifier, title: "GPU")
        #expect(first.uniqueIdentifier == renamed.uniqueIdentifier)
        #expect(MenuBarItemDisplayName.displayName(for: renamed) == "GPU")
        #expect(renamed.displayNameWithoutLabel == "GPU")
        #expect(MenuBarItemDisplayName.displayName(for: renamed, customNames: [first.uniqueIdentifier: "Work"]) == "Work")
        #expect(renamed.isUserActionable && AuthoredLayout.isPersistable(renamed))
        #expect(PositionTableKeys.statusKey(for: first) == PositionTableKeys.statusKey(for: renamed))
    }

    @Test("Only named widgets belonging to this copy of Rebrab use the widget title")
    func scopedNames() throws {
        let id = "Rebrab.Widget.\(UUID().uuidString)"
        #expect(try item(identifier: id, title: "Another app", owner: "com.example.app").widgetTitle == nil)
        #expect(try item(identifier: "Rebrab.Widget.fake", title: "Fake").widgetTitle == nil)
        #expect(try item(identifier: id, title: id).widgetTitle == nil)
        #expect(try item(identifier: id, title: "A\nB").widgetTitle == "A B")
    }

    @Test("A delivered action that opens no window ends every dispatch path, without claiming a menu opened")
    func deliveredAction() {
        typealias Result = MenuBarItemManager.RevealClickAttemptOutcome
        for method in ConcealedItemOpenMethod.allCases {
            #expect(Result.delivered(via: method, reacted: false) == .deliveredUnseen(method))
            #expect(Result.delivered(via: method, reacted: true) == .opened(method))
        }
    }

    @Test("A widget of this copy of Rebrab is always pressed, so its click never moves the pointer")
    func widgetsArePressed() async throws {
        let id = "Rebrab.Widget.\(UUID().uuidString)"
        let manager = MenuBarItemManager()
        let widget = try item(identifier: id, title: "Mute")
        let other = try item(identifier: id, title: "Mute", owner: "com.example.other.module.widgets")
        #expect(await manager.plannedOpenMethod(for: widget, button: .left, modifiers: [], onAnotherDisplay: false) == .pressInPlace)
        #expect(await manager.plannedOpenMethod(for: other, button: .left, modifiers: [], onAnotherDisplay: false) == nil)
    }
}
