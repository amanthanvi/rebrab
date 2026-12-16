//
//  WidgetMenuEditorTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import SwiftUI
import Testing
@testable import WidgetsCore

@Suite("Choosing a widget menu action")
struct WidgetMenuEditorTests {
    @Test("A template names a new draft, wires its outputs and never adds a destructive action")
    func templates() {
        #expect(!WidgetTemplate.available(offersNowPlaying: false).contains(.nowPlaying))
        for template in WidgetTemplate.available(offersNowPlaying: true) {
            let first = template.draft(among: [])
            let second = template.draft(among: [first])
            #expect(first.title != second.title && first.id != second.id)
            #expect(first.nodes.contains { $0.kind.showsInBar })
            if template == .weather {
                #expect(WidgetValidator.issues(in: first, among: []) == [.weatherSetup(node: "n1")])
            } else {
                #expect(WidgetValidator.issues(in: first, among: []).isEmpty)
            }
            if template == .nowPlaying { #expect(first.nowPlayingFields == [.title]) }
            if template == .gpu { #expect(first.sourceNeeds == [.gpu]) }
            if template == .controls {
                let now = Date()
                let result = WidgetEvaluator.evaluate(first, context: FlowContext(now: now, startedAt: now, readings: SourceReadings()))
                #expect(result.presentation.menu.compactMap { $0.action?.kind } == [WidgetAction.appearance, WidgetAction.mute, WidgetAction.openTrash])
            }
        }
    }

    @Test("The utility pickers offer only validated, localized targets and display old toggle entries")
    func choices() {
        for (kind, values) in [
            (WidgetAction.appearance, ["toggle", "light", "dark"]),
            (WidgetAction.mute, ["toggle", "mute", "unmute"]),
            (WidgetAction.desktopIcons, ["toggle", "hide", "show"]),
        ] {
            let choices = WidgetAction.choices(forKind: kind)
            #expect(choices.map(\.id) == values)
            #expect(choices.allSatisfy { !$0.title.isEmpty && ActionPolicy.isAllowed(WidgetAction(kind: kind, target: $0.id)) })
            #expect(WidgetAction(kind: kind, target: "").pickerSelection == "toggle")
            #expect(WidgetAction(kind: kind, target: values[1].uppercased()).pickerSelection == values[1])
        }
        #expect(WidgetAction.choices(forKind: WidgetAction.emptyTrash).isEmpty)
    }

    @Test("Changing an action never silently converts a document to a program or reuses a target")
    func changingKind() {
        var entry = MenuEntry(title: "Open", action: .openFile("/local/document"))
        entry.action?.extras = ["newField": .bool(true)]
        let before = entry
        entry.chooseAction(WidgetAction.openFile)
        #expect(entry == before)
        entry.chooseAction(WidgetAction.runScript)
        #expect(entry.action == WidgetAction(kind: WidgetAction.runScript, target: ""))
        entry.chooseAction(WidgetAction.mute)
        #expect(entry.action?.target == "toggle")
        entry.chooseAction(WidgetAction.emptyTrash)
        #expect(entry.action?.target == "")
        entry.chooseAction("")
        #expect(entry.action == nil)
    }

    @Test("An unfinished shortcut stays editable but cannot run")
    func keyboard() {
        var edited = KeyboardShortcut.editing("")
        #expect(edited.key == "" && edited.modifiers.isEmpty)
        edited.modifiers.insert(.command)
        #expect(KeyboardShortcut.parse(edited.text) == nil)
        #expect(KeyboardShortcut.editing(edited.text) == edited)
        edited.key = "q"
        #expect(KeyboardShortcut.parse(edited.text) == edited)
        edited.modifiers = [.shift]
        #expect(KeyboardShortcut.editing(edited.text) == edited)
        #expect(!ActionPolicy.isAllowed(WidgetAction(kind: WidgetAction.performShortcut, target: edited.text)))
        #expect(KeyboardShortcut.editing("cmd+badKey").key.isEmpty)
        #expect(KeyboardShortcut.editing("CTRL+shift+4").text == "ctrl+shift+4")
    }

    @MainActor
    @Test("An indeterminate Automation check sends no command", arguments: [AppleEventResult.failed, .timedOut])
    func unavailableAutomation(status: AppleEventResult) async {
        let environment = FakeEnvironment()
        environment.authorization = status
        for kind in [WidgetAction.emptyTrash, WidgetAction.appearance] {
            let result = await ActionRunner.run(WidgetAction(kind: kind, target: ""), in: environment)
            #expect(result != .ran)
        }
        #expect(environment.scripts.isEmpty)
    }

    @MainActor
    @Test("The menu editor draws the shortcut, utility and file controls without running them")
    func render() {
        let entries = WidgetAction.runnableKinds.map {
            MenuEntry(title: $0, action: WidgetAction(kind: $0, target: $0 == WidgetAction.performShortcut ? "cmd+shift+4" : ""))
        }
        let node = WidgetNode(id: "menu", name: "Menu", kind: .menu(MenuSettings(entries: entries)))
        let widget = WidgetDefinition(title: "Controls", nodes: [node])
        let host = NSHostingView(rootView: Form { NodeSettingsEditor(node: .constant(node), widget: widget) }.formStyle(.grouped))
        host.frame = CGRect(x: 0, y: 0, width: 500, height: 5000)
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.width > 0)
    }
}
