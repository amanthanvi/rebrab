//
//  RevealLockPickerAndOutOfRoomTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056, wringer 02#2 and 06#1: the Settings Layout pane's out-of-room warning names a folded folder icon as its
/// folder is shown now, never by a saved label that still names a locked member, and the icon picker's tasks end when it
/// closes. No window is ordered in.
@MainActor
@Suite("Reveal lock: the out-of-room warning's folder names and the icon picker's tasks", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct RevealLockPickerAndOutOfRoomTests {
    private static let alpha = RevealLockListsWorld.item(app: "Alpha", "Alpha")
    private static let beta = RevealLockListsWorld.item(app: "Beta", "Beta")

    @Test("A folded folder icon is named without its member behind the lock, though its saved label still names it")
    func outOfRoomNamesAFolderAsShown() throws {
        let lists = try RevealLockListsWorld()
        lists.name([Self.alpha, Self.beta])
        let group = try #require(lists.appState.itemGroupManager.createGroup(name: nil, items: [Self.alpha, Self.beta]))
        let key = GroupFolders.autosaveName(for: group.id)
        let icon = LayoutEditorWorld.item(MenuBarItemTag(namespace: .thaw, title: key, instanceIndex: 0))
        lists.world.seat([Self.alpha, Self.beta, icon], in: .visible)
        lists.assign([Self.alpha.uniqueIdentifier: .hidden])
        let stale = ListFormatter.localizedString(byJoining: ["Alpha", "Beta"])
        Defaults.store.set([key: stale], forKey: GroupFolders.labelsKey)
        try #require(icon.displayName == stale, "the label saved before the move")

        let names = OutOfRoomSync.names(true, visibleItems: [icon], folded: [icon.canonicalIdentifier], appState: lists.appState)
        #expect(names == ["Beta"])
    }

    @Test("Closing the picker ends its lock and title tasks, and a new item's replace the last")
    func closingThePickerEndsItsTasks() {
        let tasks = ItemIconPicker.Tasks()
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        let center = NotificationCenter()
        tasks.end(whenClosing: window, center: center)
        let first = Task<Void, Never> { _ = try? await Task.sleep(for: .seconds(3600)) }
        let screening = Task<Void, Never> { _ = try? await Task.sleep(for: .seconds(3600)) }
        let naming = Task<Void, Never> { _ = try? await Task.sleep(for: .seconds(3600)) }
        tasks.screening = first
        tasks.screening = screening
        tasks.naming = naming
        #expect(first.isCancelled && !screening.isCancelled)

        center.post(name: NSWindow.willCloseNotification, object: window)
        #expect(screening.isCancelled && naming.isCancelled && tasks.screening == nil && tasks.naming == nil)
    }

    @Test("The picker's own window, never ordered in here, ends its tasks as it closes")
    func thePickersWindowEndsItsTasks() {
        let window = ItemIconPicker.makeWindow()
        let screening = Task<Void, Never> { _ = try? await Task.sleep(for: .seconds(3600)) }
        ItemIconPicker.tasks.screening = screening
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        #expect(screening.isCancelled && ItemIconPicker.tasks.screening == nil)
    }
}
