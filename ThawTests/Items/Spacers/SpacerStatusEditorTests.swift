//
//  SpacerStatusEditorTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import SwiftUI
import Testing
@testable import Thaw

@MainActor
@Suite(.serialized, .scratchDefaults)
struct SpacerStatusEditorTests {
    @Test("Plain, modified, contextual and assistive presses leave Command-drag alone")
    func gestures() {
        func action(_ type: NSEvent.EventType?, _ flags: NSEvent.ModifierFlags = [], guarded: Bool = false) -> SpacerStatusEditor.Action? {
            SpacerStatusEditor.action(event: type, flags: flags, requiresOption: guarded)
        }
        #expect(action(.leftMouseUp) == .edit)
        #expect(action(.leftMouseUp, guarded: true) == nil)
        #expect(action(.leftMouseUp, .option, guarded: true) == .edit)
        #expect(action(.leftMouseUp, .control, guarded: true) == .context)
        #expect(action(.rightMouseUp, guarded: true) == .context)
        #expect(action(.leftMouseUp, [.option, .command]) == nil)
        #expect(action(.leftMouseDragged) == nil)
        #expect(action(.mouseCancelled) == nil)
        #expect(action(.rightMouseUp, .command) == nil)
        #expect(action(nil, guarded: true) == .edit)
        #expect(action(.keyDown, guarded: true) == .edit)
    }

    @Test("The real button and menu identify only the clicked spacer, including in Simple Mode")
    func menuAndUndo() throws {
        let world = LayoutEditorWorld()
        let app = world.appState
        app.settings.general.simpleMode = true
        let manager = app.spacerManager
        defer { manager.replaceSpacers([]) }
        let first = try #require(manager.addSpacer())
        let other = try #require(manager.addSpacer())
        let button = try #require(manager.statusButton(for: first.id))
        #expect(button.identifier?.rawValue == first.id.uuidString)
        #expect(button.target === manager)
        #expect(button.action == #selector(MenuBarSpacerManager.spacerClicked(_:)))
        let editor = manager.statusEditor
        let menu = try #require(editor.menu(for: first.id, in: app))
        let edit = try #require(editor.active)
        #expect(edit.anchor === button)
        #expect(edit.current == first)
        #expect(menu.items.map(\.title) == [String(localized: "Edit Spacer…"), MenuBarSpacerManager.removeActionName])
        manager.setWidth(80, for: first.id)
        #expect(edit.current?.width == 80)

        let undo = app.layoutUndo
        undo.groupsByEvent = false
        defer { undo.groupsByEvent = true }
        undo.beginUndoGrouping()
        menu.performActionForItem(at: 1)
        undo.endUndoGrouping()
        #expect(manager.spacers == [other])
        #expect(edit.current == nil)
        #expect(undo.undoActionName == MenuBarSpacerManager.removeActionName)
        undo.undo()
        #expect(manager.spacers.map(\.id) == [first.id, other.id])
        #expect(manager.statusButton(for: first.id) !== button)
        menu.performActionForItem(at: 1)
        #expect(manager.spacers.first?.width == 80)
    }

    @Test("A new edit, replacement profile or Zen retires the original menu even for a reused UUID")
    func staleMenus() throws {
        let world = LayoutEditorWorld()
        let app = world.appState
        let manager = app.spacerManager
        let editor = manager.statusEditor
        defer { manager.replaceSpacers([]) }
        let spacer = try #require(manager.addSpacer())
        let first = try #require(editor.menu(for: spacer.id, in: app))
        let second = try #require(editor.menu(for: spacer.id, in: app))
        first.performActionForItem(at: 1)
        editor.finished(first)
        #expect(editor.active?.current == spacer)
        let next = MenuBarSpacer(id: spacer.id, width: 60, content: .text("New"))
        #expect(manager.replaceSpacers([next]))
        second.performActionForItem(at: 1)
        #expect(manager.spacers == [next])
        let finalMenu = try #require(editor.menu(for: spacer.id, in: app))
        app.menuBarManager.isZenModeActive = true
        defer { app.menuBarManager.isZenModeActive = false }
        finalMenu.performActionForItem(at: 1)
        #expect(editor.menu(for: spacer.id, in: app) == nil)
        #expect(manager.spacers == [next])
        #expect(!app.layoutUndo.canUndo)
    }

    @Test("Hiding a section dismisses the edit. A relocked spacer refuses actions from either menu")
    func concealmentAndRelocking() throws {
        let world = try FolderRestoreWorld()
        let app = world.appState
        let manager = app.spacerManager
        manager.performSetup(controller: world.controller)
        defer { manager.replaceSpacers([]) }
        let spacer = try #require(manager.addSpacer(in: .hidden, at: 0, order: [], undoManager: nil))
        let editor = manager.statusEditor
        #expect(editor.menu(for: spacer.id, in: app) == nil)
        world.controller.show(.hidden, reconcileBoundary: false, synchronizeOrder: false)
        let hiddenMenu = try #require(editor.menu(for: spacer.id, in: app))
        let session = try #require(editor.active)
        world.controller.hideRevealedSections()
        #expect(editor.active == nil)
        #expect(session.current == nil)
        world.controller.show(.hidden, reconcileBoundary: false, synchronizeOrder: false)
        hiddenMenu.performActionForItem(at: 1)
        let current = try #require(editor.menu(for: spacer.id, in: app))
        let layout = NSMenu()
        LayoutBarItemMenu.addSpacerEntries(to: layout, spacer: spacer.id, appState: app)
        let remove = layout.indexOfItem(withTitle: MenuBarSpacerManager.removeActionName)
        try #require(remove >= 0)
        try world.lock([.hidden], answering: [])
        current.performActionForItem(at: 1)
        layout.performActionForItem(at: remove)
        #expect(manager.spacers == [spacer])
        #expect(editor.menu(for: spacer.id, in: app) == nil)
        #expect(world.script.asked == 0)
        #expect(!app.layoutUndo.canUndo)
    }

    @Test("Earlier profiles leave the local gesture unchanged. Capturing and resetting round-trip the new choice")
    func legacy() throws {
        let settings = LayoutEditorWorld().appState.settings
        #expect(!settings.layout.requireOptionForSpacerEdit)
        settings.layout.requireOptionForSpacerEdit = true
        let old = try JSONDecoder().decode(GeneralSettingsSnapshot.self, from: JSONEncoder().encode(GeneralSettingsSnapshot.defaults))
        #expect(old.requireOptionForSpacerEdit == nil)
        old.apply(to: settings)
        #expect(settings.layout.requireOptionForSpacerEdit)
        let saved = try JSONEncoder().encode(GeneralSettingsSnapshot.capture(from: settings))
        settings.resetLayout()
        #expect(!settings.layout.requireOptionForSpacerEdit)
        try JSONDecoder().decode(GeneralSettingsSnapshot.self, from: saved).apply(to: settings)
        #expect(settings.layout.requireOptionForSpacerEdit)
    }

    @Test("The popover fits translated labels and its accessible Remove edits only the current spacer", .requiresDrawing)
    func liveControls() async throws {
        let world = LayoutEditorWorld()
        let app = world.appState
        let manager = app.spacerManager
        defer { manager.replaceSpacers([]) }
        let spacer = try #require(manager.addSpacer())
        let menu = try #require(manager.statusEditor.menu(for: spacer.id, in: app))
        defer { manager.statusEditor.finished(menu) }
        let edit = try #require(manager.statusEditor.active)
        for language in ["de", "es", "fr", "ja", "pt-BR", "zh-Hans", "en"] {
            let scheme: ColorScheme = language == "de" || language == "ja" ? .dark : .light
            let locale = Locale(identifier: language)
            let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try #require(Bundle(path: path))
            let remove = String(localized: "Remove this spacer", bundle: bundle)
            let content: MenuBarSpacerContent = language == "fr" ? .symbol("invalid.symbol.name") : .text("Focus")
            manager.setContent(content, for: spacer.id, undoManager: nil)
            let view = SpacerPopover(edit: edit)
                .environment(\.locale, locale)
                .environment(\.colorScheme, scheme)
                .preferredColorScheme(scheme)
            let render = OffscreenRender(view, size: CGSize(width: 388, height: 160))
            render.host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            let ready = await render.settle(within: .seconds(3)) { !render.elements(role: .button, label: remove).isEmpty }
            #expect(ready, "Missing Remove action in \(language)")
            #expect(render.host.fittingSize.width <= 388)
            #expect(render.host.fittingSize.height <= 160)
            Attachment.record(try render.png(), named: "live-spacer-\(language).png")
            let width = String(localized: "Width", bundle: bundle)
            let slider = try #require(render.elements(role: .slider, label: width).first)
            if language == "en" {
                _ = slider.perform(NSSelectorFromString("accessibilityPerformIncrement"))
                #expect(edit.current?.width == spacer.width + 4)
                try render.press(remove)
                #expect(manager.spacers.isEmpty)
                #expect(edit.current == nil)
            }
        }
    }
}
