//
//  WidgetPrimaryActionTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import Testing
@testable import WidgetsCore

@Suite("One-click widget actions")
struct WidgetPrimaryActionTests {
    private let beep = WidgetAction(kind: WidgetAction.beep, target: "")
    private let mute = WidgetAction(kind: WidgetAction.mute, target: "toggle")

    private func sample(_ action: WidgetAction? = nil) -> WidgetDefinition {
        let menu = MenuSettings(entries: [
            MenuEntry(id: "one", title: "Button", action: beep),
            MenuEntry(id: "two", title: "Button", action: action ?? mute),
            MenuEntry(id: "info", title: "Reading"),
        ])
        return WidgetDefinition(title: "Test", nodes: [
            WidgetNode(id: "icon", name: "Icon", kind: .icon(IconSettings())),
            WidgetNode(id: "menu", name: "Menu", kind: .menu(menu)),
        ])
    }

    private func render(_ widget: WidgetDefinition) -> WidgetPresentation {
        let now = Date()
        return WidgetEvaluator.evaluate(widget, context: FlowContext(now: now, startedAt: now, readings: SourceReadings())).presentation
    }

    @Test("The choice is explicit and stable across a save, rename, and reorder")
    func choice() throws {
        var widget = sample()
        #expect(widget.primaryEntryID == nil)
        #expect(widget.primaryChoices.map(\.id) == ["one", "two"])
        #expect(Set(widget.primaryChoices.map(\.label)).count == 2)
        for id in ["info", "missing", ""] {
            widget.choosePrimaryEntry(id)
            #expect(widget.primaryEntryID == nil)
        }
        widget.choosePrimaryEntry("two")
        #expect(render(widget).primary?.action == mute)
        let saved = try WidgetLibrary(widgets: [widget]).encoded()
        #expect(WidgetLibrary.decode(saved).widgets == [widget])
        guard case var .menu(menu) = widget.nodes[1].kind else { return }
        menu.entries.reverse()
        menu.entries[1].title = "Renamed"
        widget.nodes[1].kind = .menu(menu)
        #expect(render(widget).primary?.title == "Renamed")
        #expect(render(widget).primary?.action == mute)
        widget.choosePrimaryEntry(nil)
        #expect(render(widget).primary == nil)
    }

    @Test("Editing a target or action, removing its entry or step, and conflicting IDs revoke a direct action")
    func revocation() throws {
        var widget = sample()
        widget.choosePrimaryEntry("two")
        #expect(widget.removingNode("menu").primaryEntryID == nil)
        guard case let .menu(menu) = widget.nodes[1].kind else { return }
        for newAction in [nil, beep, WidgetAction(kind: WidgetAction.mute, target: "mute")] {
            var changed = widget
            var edited = menu
            edited.entries[1].action = newAction
            changed.nodes[1].kind = .menu(edited)
            #expect(changed.primaryEntryID == nil)
        }
        var removed = menu
        removed.entries.remove(at: 1)
        var draft = widget
        draft.nodes[1].kind = .menu(removed)
        #expect(draft.primaryEntryID == nil)
        widget.nodes.append(WidgetNode(id: "extra", name: "Extra", kind: .menu(menu)))
        widget.choosePrimaryEntry("two")
        #expect(widget.primaryEntryID == nil)
        #expect(render(widget).primary == nil)
        #expect(try WidgetLibrary.decode(WidgetLibrary(widgets: [widget]).encoded()).unreadable.count == 1)
    }

    @Test("The normal menu is used when the selected line has no value, is gated off or is unavailable")
    func visibility() {
        var widget = sample()
        widget.choosePrimaryEntry("two")
        widget.nodes[1].gate = "flag"
        widget.nodes.append(WidgetNode(id: "flag", name: "Flag", kind: .variable(VariableSettings(initialValue: ""))))
        #expect(render(widget).primary == nil)
        widget.nodes[1].gate = nil
        guard case var .menu(menu) = widget.nodes[1].kind else { return }
        menu.entries[1].title = "{value}"
        menu.entries[1].input = "flag"
        widget.nodes[1].kind = .menu(menu)
        #expect(render(widget).primary == nil)
        #expect(render(widget).menu.count == 2)
        widget.nodes[1].kind = sample().nodes[1].kind
        #expect(render(widget).primary?.action == mute)
        widget.isEnabled = false
        #expect(render(widget).primary == nil)
        widget.isEnabled = true
        widget.nodes.removeFirst()
        #expect(render(widget).primary == nil)
    }

    @Test("Unknown kinds and invalid data never select an action")
    func decoding() throws {
        for (kind, id) in [("future", "two"), (WidgetAction.mute, "gone"), (WidgetAction.mute, "info")] {
            let widget = sample(WidgetAction(kind: kind, target: ""))
            guard case var .object(fields) = try JSONValue(encoding: widget) else { return }
            for value in [JSONValue.string(id), .number(42), .null] {
                fields["primaryEntryID"] = value
                let data = try JSONEncoder().encode(JSONValue.object(fields))
                let loaded = try JSONDecoder().decode(WidgetDefinition.self, from: data)
                #expect(loaded == widget)
            }
        }
    }
}

extension WidgetPrimaryActionTests {
    @MainActor
    @Test("Only a deliberately chosen, unchanged program can run directly. Saving a widget never saves that grant.")
    func scriptChoice() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let program = folder.appending(path: "fixture")
        try Data("fixture".utf8).write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: program.path)
        let environment = FakeEnvironment()
        var action = WidgetAction(kind: WidgetAction.runScript, target: program.path)
        var untrusted = sample(action)
        untrusted.choosePrimaryEntry("two")
        #expect(untrusted.primaryEntryID == nil)
        #expect(await ActionRunner.run(action, in: environment, from: .primaryClick) != .ran)
        action.chooseProgram(program)
        var widget = sample(action)
        widget.choosePrimaryEntry("two")
        let selected = try #require(render(widget).primary?.action)
        #expect(environment.calls.isEmpty)
        #expect(await ActionRunner.run(selected, in: environment, from: .primaryClick) == .ran)
        #expect(environment.calls == ["run \(selected.target)"])
        guard case var .object(fields) = try JSONValue(encoding: widget) else { return }
        #expect(fields["primaryEntryID"] == nil)
        fields["primaryEntryID"] = .string("two")
        let data = try JSONEncoder().encode(JSONValue.object(fields))
        let decoded = try JSONDecoder().decode(WidgetDefinition.self, from: data)
        #expect(decoded.primaryEntryID == nil)
        let restored = try #require(render(decoded).menu[1].action)
        #expect(restored.programSelection == nil)
        #expect(await ActionRunner.run(restored, in: environment, from: .primaryClick) != .ran)
        action.target += "changed"
        #expect(action.programSelection == nil)
        try Data("replacement".utf8).write(to: program)
        #expect(await ActionRunner.run(selected, in: environment, from: .primaryClick) != .ran)
        #expect(environment.calls.count == 1)
    }

    @MainActor
    @Test("The action button keeps a secondary menu, keyboard activation and an accessible Show menu command")
    func interaction() throws {
        var widget = sample()
        let button = NSButton()
        var runs: [WidgetAction] = []
        var sources: [ActionRunner.Source] = []
        var opened: [NSMenu] = []
        var attached: NSMenu?
        let actions = WidgetButtonActions(run: { action, source in
            runs.append(action)
            sources.append(source)
        }, show: { menu, _ in opened.append(menu) })
        func update() {
            actions.update(button, title: widget.title, presentation: render(widget)) { attached = $0 }
        }
        update()
        let original = try #require(attached)
        #expect(original.items.map(\.title) == ["Button", "Button", "Reading"])
        #expect(original.items.map(\.isEnabled) == [true, true, false])
        #expect(button.action == nil)
        widget.choosePrimaryEntry("two")
        update()
        update()
        #expect(attached == nil)
        #expect(button.target === actions)
        #expect(button.accessibilityHelp()?.contains("Button") == true)
        let command = try #require(button.accessibilityCustomActions()?.first)
        #expect(!command.name.isEmpty)
        actions.press(button, event: .rightMouseUp, flags: [])
        actions.press(button, event: .leftMouseUp, flags: .control)
        actions.press(button, event: .keyDown, flags: .control)
        #expect(command.handler?() == true)
        #expect(opened == [original, original, original, original])
        #expect(runs.isEmpty)
        actions.press(button, event: .leftMouseUp, flags: [])
        actions.press(button, event: .keyDown, flags: [])
        actions.press(button, event: nil, flags: [])
        #expect(runs == [mute, mute, mute])
        original.performActionForItem(at: 0)
        #expect(runs.last == beep)
        #expect(sources == [.primaryClick, .primaryClick, .primaryClick, .menu])
        widget.nodes[1].gate = "notAvailable"
        update()
        #expect(button.target == nil && button.action == nil)
        #expect(button.accessibilityCustomActions()?.isEmpty != false)
        #expect(attached?.items.first?.title == widget.title)
        #expect(attached?.items.first?.isEnabled == false)
        original.performActionForItem(at: 1)
        #expect(runs.count == 4)
        widget.nodes[1].gate = nil
        update()
        button.isEnabled = false
        actions.press(button, event: .leftMouseUp, flags: [])
        actions.clear(button)
        button.isEnabled = true
        actions.press(button, event: .leftMouseUp, flags: [])
        #expect(command.handler?() == false)
        original.performActionForItem(at: 1)
        #expect(runs.count == 4)
    }

    @MainActor
    @Test("A second press closes the context menu without also running the primary action")
    func closeMenu() throws {
        var widget = sample()
        widget.choosePrimaryEntry("two")
        let button = NSButton()
        var runs: [WidgetAction] = []
        let actions = WidgetButtonActions(run: { action, _ in runs.append(action) }, show: { _, button in
            button.performClick(nil)
        })
        actions.update(button, title: widget.title, presentation: render(widget)) { _ in }
        let command = try #require(button.accessibilityCustomActions()?.first)
        #expect(command.handler?() == true)
        #expect(runs.isEmpty)
        button.performClick(nil)
        #expect(runs == [mute])
    }

    @MainActor
    @Test("Direct actions keep the target checks, confirmations and Automation denial")
    func gates() async {
        let env = FakeEnvironment()
        env.confirmAnswer = false
        env.authorization = .notAuthorized
        #expect(await ActionRunner.run(.openURL("file:///tmp/blocked"), in: env, from: .primaryClick) != .ran)
        #expect(env.calls.isEmpty)
        for kind in [WidgetAction.emptyTrash, WidgetAction.lockImmediately] {
            let action = WidgetAction(kind: kind, target: "")
            #expect(await ActionRunner.run(action, in: env, from: .primaryClick) == .cancelled)
        }
        let appearance = WidgetAction(kind: WidgetAction.appearance, target: "toggle")
        #expect(await ActionRunner.run(appearance, in: env, from: .primaryClick) != .ran)
        #expect(env.calls == ["confirm", "confirm", "authorize com.apple.systemevents"])
        #expect(env.scripts.isEmpty)
    }

    @MainActor
    @Test("The widget picker draws with choices and after a selection, without starting the engine")
    func picker() {
        var widget = sample()
        for id in [nil, "two"] {
            widget.choosePrimaryEntry(id)
            let host = NSHostingView(rootView: WidgetEditorView(widget: widget, engine: WidgetEngine()) {})
            host.frame = CGRect(x: 0, y: 0, width: 480, height: 1600)
            host.layoutSubtreeIfNeeded()
            #expect(host.fittingSize.width > 0)
        }
    }
}
