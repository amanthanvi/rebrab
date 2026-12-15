//
//  MenuBarSearchPanelActivationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Combine
import MenuBarModel
import Testing
@testable import Thaw

@MainActor
@Suite("Search panel activation", .serialized, .scratchDefaults)
struct MenuBarSearchPanelActivationTests {
    nonisolated enum Forwarding: Equatable, Sendable {
        case click(CGDirectDisplayID?, CGMouseButton, ItemClickModifiers)
        case showOnly
    }

    @MainActor
    private final class Fixture {
        let world = LayoutEditorWorld()
        let item = LayoutEditorWorld.item("Activation")
        let panel: MenuBarSearchPanel
        let displayInvalidations = PassthroughSubject<Void, Never>()
        let workspace = NotificationCenter()
        let windows = NotificationCenter()
        let anchor = NSView()
        var windowDisplay: CGDirectDisplayID? = 1
        var attached: Set<CGDirectDisplayID> = [1, 2]
        var routes = [Forwarding]()
        var announced = [String]()
        var isKeyWindow = false

        init() {
            panel = MenuBarSearchPanel(windowNotifications: windows)
            world.seat([item])
            panel.performSetup(with: world.appState, displayInvalidations: displayInvalidations, workspaceNotifications: workspace)
            panel.activationEnvironment.readWindowDisplay = { [weak self] _ in self?.windowDisplay }
            panel.activationEnvironment.displayIsAttached = { [weak self] id in self?.attached.contains(id) == true }
            panel.activationEnvironment.waitUntilClosed = { _ in }
            panel.activationEnvironment.presentWindow = { _ in }
            panel.activationEnvironment.isKeyWindow = { [weak self] _ in self?.isKeyWindow == true }
            panel.activationEnvironment.announce = { [weak self] message in self?.announced.append(message()) }
            panel.activationEnvironment.showWithoutClicking = { [weak self] item, _ in
                #expect(item.uniqueIdentifier == self?.item.uniqueIdentifier)
                self?.routes.append(.showOnly)
            }
            MenuBarItemActivationTesting.intercept = { [weak self] manager, item, display, button, modifiers in
                guard let self, manager === world.appState.itemManager else { return nil }
                #expect(item.uniqueIdentifier == self.item.uniqueIdentifier)
                routes.append(.click(display, button, modifiers))
                return .completed(reactionObserved: true)
            }
            show()
        }

        func show() {
            panel.show()
            panel.itemActionsAnchor = anchor
            panel.model.selection = MenuBarSearchModel.ItemID(item)
        }

        func finish() {
            panel.close()
            MenuBarItemActivationTesting.intercept = nil
        }

        func postSpaceChange() {
            workspace.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        }
    }

    @Test("Every Search click uses the attached display of the moved window", arguments: [
        (SearchActivation.click, Forwarding.click(2, .left, [])),
        (.rightClick, .click(2, .right, [])),
        (.optionClick, .click(2, .left, .option)),
        (.optionRightClick, .click(2, .right, .option)),
    ])
    func searchClickUsesCurrentAttachedDisplayForEveryVariant(
        action: SearchActivation,
        expected: Forwarding
    ) async throws {
        let fixture = Fixture()
        defer { fixture.finish() }
        fixture.windowDisplay = 2
        let task = try #require(fixture.panel.activate(fixture.item, as: action))
        await task.value
        #expect(fixture.routes == [expected])
        #expect(fixture.panel.model.recents.identifiers.count == 1)
        #expect(fixture.announced.count == 1)
    }

    @Test("Search refuses a missing display or a stale admission before all three effects", arguments: [
        "closed", "missing", "detachedAtAdmission", "detachedDuringWait", "space", "display", "reopen",
    ])
    func searchDeclinesBeforeAnyEffects(change: String) async {
        let fixture = Fixture()
        defer { fixture.finish() }
        if change == "closed" { fixture.panel.close() }
        let showing = fixture.panel.activationState.showing
        let recents = fixture.panel.model.recents.identifiers
        if change == "missing" { fixture.windowDisplay = nil }
        if change == "detachedAtAdmission" { fixture.attached = [] }
        fixture.panel.activationEnvironment.waitUntilClosed = { [weak fixture] _ in
            guard let fixture else { return }
            switch change {
            case "detachedDuringWait": fixture.attached = []
            case "space": fixture.postSpaceChange()
            case "display": fixture.displayInvalidations.send()
            case "reopen": fixture.show()
            default: break
            }
        }

        let task = fixture.panel.activate(fixture.item)
        if change == "closed" || change == "missing" || change == "detachedAtAdmission" {
            #expect(task == nil)
            #expect(fixture.panel.activationState.showing == showing)
        }
        await task?.value
        #expect(fixture.routes.isEmpty)
        #expect(fixture.announced.isEmpty)
        #expect(fixture.panel.model.recents.identifiers == recents)
    }

    @Test("Show-only skips display lookup and still checks its Space and showing", arguments: ["valid", "space", "reopen"])
    func searchShowOnlyNeedsNoClickDisplay(change: String) async throws {
        let fixture = Fixture()
        defer { fixture.finish() }
        fixture.panel.activationEnvironment.readWindowDisplay = { _ in
            Issue.record("Show-only attempted to resolve a click display")
            return nil
        }
        fixture.panel.activationEnvironment.waitUntilClosed = { [weak fixture] _ in
            if change == "space" { fixture?.postSpaceChange() }
            if change == "reopen" { fixture?.show() }
        }
        let recents = fixture.panel.model.recents.identifiers
        let task = try #require(fixture.panel.activate(fixture.item, as: .showOnly))
        await task.value
        #expect(fixture.routes == (change == "valid" ? [.showOnly] : []))
        #expect(fixture.announced.count == (change == "valid" ? 1 : 0))
        if change != "valid" { #expect(fixture.panel.model.recents.identifiers == recents) }
    }

    @Test("The tracked menu's choice survives menuDidClose, while cancel and old choices have no effects", arguments: [
        "chosen", "cancelled", "cancelledWithKey", "replaced", "replacementLosesKey",
    ])
    func searchMenuActionsSurviveMenuClose(change: String) async {
        let fixture = Fixture()
        defer { fixture.finish() }
        let panel = fixture.panel
        panel.activationEnvironment.popUp = { [weak panel, weak fixture] menu, _ in
            guard let panel, let fixture else { return }
            panel.menuDidClose(menu)
            #expect(panel.activationState.showing != nil)
            if change == "cancelledWithKey" { fixture.isKeyWindow = true }
            if change == "replaced" || change == "replacementLosesKey" { fixture.show() }
            if change == "replacementLosesKey" {
                fixture.windows.post(name: NSWindow.didResignKeyNotification, object: panel)
                #expect(panel.activationState.showing == nil, "The old popup cannot suppress the new showing's loss of key")
            }
            fixture.windowDisplay = 2
            if !change.hasPrefix("cancelled"), let choice = menu.items.dropFirst().first {
                _ = choice.target?.perform(choice.action)
            }
        }
        let recents = panel.model.recents.identifiers
        panel.presentItemActions()
        #expect((panel.activationState.showing != nil) == (change == "replaced" || change == "cancelledWithKey"))
        for _ in 0 ..< 30 where fixture.routes.isEmpty { await Task.yield() }
        let expected: [Forwarding] = change == "chosen" ? [.click(2, .right, [])] : []
        #expect(fixture.routes == expected)
        if change != "chosen" {
            #expect(fixture.announced.isEmpty)
            #expect(panel.model.recents.identifiers == recents)
        }
    }
}
