//
//  RevealLockHostUnlockTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056, wringer 01#5 and 06#1 with 06#8: in a Layout window unlocked on its own, its Visible bar, editor, renames
/// and grouping show and act on what the Unlock opened, while the lock still holds everywhere else; the Unlock's lapse and a
/// benign relock take it away again and move the screening revision. Bars are built but never put in a window.
@MainActor
@Suite("Reveal lock: a Layout window's own Unlock", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct RevealLockHostUnlockTests {
    /// Pal's two items: one assigned to Hidden puts the other, never assigned and drawn in Visible, behind Hidden's lock.
    private static let palHidden = RevealLockListsWorld.item(app: "Pal", "PalHidden")
    private static let palLoose = RevealLockListsWorld.item(app: "Pal", "PalLoose")
    private static let other = RevealLockListsWorld.item(app: "Other", "Other")
    private static let loose = palLoose.uniqueIdentifier

    private func tiles(_ container: LayoutBarContainer) -> [String] {
        container.arrangedViews.compactMap { ($0 as? LayoutBarItemView)?.item.uniqueIdentifier }
    }

    private func unlock(_ host: UUID, _ lists: RevealLockListsWorld) async {
        await LayoutBarLockedPlaceholder.unlock([.hidden], gate: lists.gate, presentationID: host, remote: nil)
    }

    @Test("The host's bar, editor, rename and grouping act on what its Unlock opened; its lapse and a benign relock end that")
    func hostUnlockOpensItsOwnSurfacesUntilItLapsesOrRelocks() async throws {
        let lists = try RevealLockListsWorld()
        lists.world.seat([Self.palLoose, Self.other], in: .visible)
        lists.world.seat([Self.palHidden], in: .hidden)
        lists.assign([Self.palHidden.uniqueIdentifier: .hidden])
        let gate = lists.gate
        let host = UUID()
        gate.presentationOpened(host)
        let selection = LayoutSelectionModel { _ in }
        selection.presentationID = host
        let scrollView = LayoutBarScrollView(appState: lists.appState, section: .visible, selection: selection)
        scrollView.translatesAutoresizingMaskIntoConstraints = true
        scrollView.frame = CGRect(x: 0, y: 0, width: 600, height: 48)
        let container = try #require(scrollView.documentView?.subviews.lazy.compactMap { $0 as? LayoutBarContainer }.first)
        container.rebuildViews()
        #expect(!tiles(container).contains(Self.loose), "locked for the host before its Unlock")
        // The bar's own observation has started before anything changes.
        for _ in 0 ..< 20 { await Task.yield() }

        var revision = gate.screeningRevision
        await unlock(host, lists)
        #expect(gate.screeningRevision > revision, "the host's own Unlock moves the screening revision")
        #expect(gate.isScreened(Self.loose), "and opens nothing anywhere else")
        await RevealLockFixture.yield { tiles(container).contains(Self.loose) }
        #expect(tiles(container).contains(Self.loose), "its Visible bar draws the item its Unlock opened")

        let units = [Self.palLoose, Self.other].map { LayoutSelection.Unit(memberIDs: [$0.uniqueIdentifier], isSelectable: true) }
        selection.update(units, in: .visible)
        selection.click(Self.loose, in: .visible, kind: .replace)
        guard case .single = LayoutItemEditor.content(selection: selection, appState: lists.appState) else {
            Issue.record("the host's editor shows the item its Unlock opened")
            return
        }
        let undo = UndoManager()
        LayoutEditUndo.rename(Self.palLoose, to: "Mine", in: host, gate: gate, undoManager: undo)
        #expect(undo.canUndo && Self.palLoose.customName == "Mine", "a rename in the host lands")
        undo.undo()
        selection.click(Self.other.uniqueIdentifier, in: .visible, kind: .toggle)
        let made = LayoutSelectionGrouping.make(selection: selection, appState: lists.appState)?.group()
        let members: Set<String>? = made.map { Set($0.memberIdentifiers) }
        #expect(members == [Self.palLoose.canonicalIdentifier, Self.other.canonicalIdentifier], "and so does grouping")

        // The Unlock runs out.
        revision = gate.screeningRevision
        lists.clock.advance(RevealGate.longestUnlock)
        gate.expire()
        #expect(gate.screeningRevision > revision, "its lapse moves the screening revision")
        await RevealLockFixture.yield { !tiles(container).contains(Self.loose) }
        #expect(!tiles(container).contains(Self.loose), "the bar drops the item locked again")

        // A benign relock (a section hid) ends a new one.
        await unlock(host, lists)
        await RevealLockFixture.yield { tiles(container).contains(Self.loose) }
        try #require(tiles(container).contains(Self.loose))
        revision = gate.screeningRevision
        gate.relock()
        #expect(gate.screeningRevision > revision, "a benign relock that ends it moves the screening revision")
        await RevealLockFixture.yield { !tiles(container).contains(Self.loose) }
        #expect(!tiles(container).contains(Self.loose), "the bar drops it again")
        withExtendedLifetime(scrollView) {}
    }
}
