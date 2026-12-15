//
//  LayoutPresentationScopeTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056, wringer 06#8: a Layout bar's views find their host through their bar's selection, and a selection's move
/// runs in its host's scope, which the controller's move check reads. Bars built without a window; nothing draws.
@MainActor
@Suite("Layout presentation scope", .serialized, .scratchDefaults)
struct LayoutPresentationScopeTests {
    @Test("A view in a Layout bar resolves its bar's host, and runs an edit in it; a view outside one has none")
    func barViewsResolveTheirSelectionsHost() throws {
        let world = LayoutEditorWorld()
        let selection = LayoutSelectionModel(announce: { _ in })
        let host = UUID()
        selection.presentationID = host
        let bar = LayoutBarScrollView(appState: world.appState, section: .hidden, selection: selection)
        let padding = try #require(bar.documentView)
        let container = try #require(padding.subviews.lazy.compactMap { $0 as? LayoutBarContainer }.first)
        #expect(RevealLockPresentationScope.id(of: container) == host)
        #expect(RevealLockPresentationScope.id(of: padding) == host)
        #expect(RevealLockPresentationScope.run(in: container) { RevealLockPresentationScope.activeID } == host)
        #expect(RevealLockPresentationScope.id(of: NSView()) == nil)
        #expect(RevealLockPresentationScope.run(in: NSView()) { RevealLockPresentationScope.activeID } == nil)

        let unhosted = LayoutBarScrollView(appState: world.appState, section: .hidden, selection: nil)
        #expect(RevealLockPresentationScope.id(of: try #require(unhosted.documentView)) == nil, "a bar without a selection has no host")
    }

    @Test("A selection's move, from a bar, the list or a menu, runs in the selection's host and in no other")
    func selectionMovesRunInTheSelectionsHost() async {
        let world = LayoutEditorWorld()
        let selection = LayoutSelectionModel(announce: { _ in })
        let actions = LayoutSelectionActions(selection: selection, appState: world.appState)
        let command = LayoutBatchMove(itemIDs: ["com.example.secret:Item"], section: .visible, placement: .end)
        var seen: [UUID?] = []
        let mover: LayoutSelectionModel.Mover = { _ in
            seen.append(RevealLockPresentationScope.activeID)
            return .refused(.moveRefused)
        }

        let host = UUID()
        selection.presentationID = host
        await actions.performMove(command, restoring: [], keepsSelection: false, onMoved: { _ in }, using: mover)
        selection.presentationID = nil
        let stray = UUID()
        await RevealLockPresentationScope.$activeID.withValue(stray) {
            await actions.performMove(command, restoring: [], keepsSelection: false, onMoved: { _ in }, using: mover)
        }
        #expect(seen == [host, nil], "the selection's own host, and none for a selection without one, whatever surrounds it")
    }
}
