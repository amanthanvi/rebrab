//
//  RevealLockLayoutTileTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056, wringer 01#5 and 02#2: a Layout tile names nothing behind a lock once a drag that fails ends, and a folder's
/// tile names the folder from its group as it is drawn, not from a saved name the app hasn't written again yet. Bars and
/// tiles are built but never put in a window.
@MainActor
@Suite("Reveal lock: Layout tiles after a failed drag and for a folder", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct RevealLockLayoutTileTests {
    /// Pal's two items: one assigned to Hidden puts the other, never assigned and drawn in Visible, behind Hidden's lock.
    private static let palHidden = RevealLockListsWorld.item(app: "Pal", "PalHidden")
    private static let palLoose = RevealLockListsWorld.item(app: "Pal", "PalLoose")
    private static let other = RevealLockListsWorld.item(app: "Other", "Other")
    private static let alpha = RevealLockListsWorld.item(app: "Alpha", "Alpha")
    private static let beta = RevealLockListsWorld.item(app: "Beta", "Beta")

    private func tiles(_ container: LayoutBarContainer) -> [String] {
        container.arrangedViews.compactMap { ($0 as? LayoutBarItemView)?.item.uniqueIdentifier }
    }

    @Test("A drag that fails after its item went behind a lock leaves no tile for it; one still listed goes back in place")
    func failedDropAfterAMoveBehindALockLeavesNoTile() throws {
        let lists = try RevealLockListsWorld()
        lists.world.seat([Self.palLoose, Self.other], in: .visible)
        lists.world.seat([Self.palHidden], in: .hidden)
        lists.assign([:])
        let scrollView = LayoutBarScrollView(appState: lists.appState, section: .visible, selection: LayoutSelectionModel { _ in })
        scrollView.translatesAutoresizingMaskIntoConstraints = true
        scrollView.frame = CGRect(x: 0, y: 0, width: 600, height: 48)
        let container = try #require(scrollView.documentView?.subviews.lazy.compactMap { $0 as? LayoutBarContainer }.first)
        container.rebuildViews()
        /// Takes a tile off the bar as a drag does, remembering where it was.
        func lift(_ id: String) throws -> LayoutBarArrangedView {
            let index = try #require(container.arrangedViews.firstIndex { ($0 as? LayoutBarItemView)?.item.uniqueIdentifier == id })
            let view = container.arrangedViews[index]
            view.oldContainerInfo = (container, index)
            container.arrangedViews.remove(at: index)
            return view
        }

        let looseTile = try lift(Self.palLoose.uniqueIdentifier)
        lists.assign([Self.palHidden.uniqueIdentifier: .hidden])
        looseTile.restoreAfterFailedDrop(wasGroupDrag: false)
        #expect(!tiles(container).contains(Self.palLoose.uniqueIdentifier), "the screened tile isn't put back")
        #expect(tiles(container) == [Self.other.uniqueIdentifier])

        let otherTile = try lift(Self.other.uniqueIdentifier)
        otherTile.restoreAfterFailedDrop(wasGroupDrag: false)
        #expect(container.arrangedViews.contains { $0 === otherTile }, "a tile still listed goes back as before")
        withExtendedLifetime(scrollView) {}
    }

    @Test("A folder's tile names it from its group as it is drawn, not from a saved name not yet written again")
    func folderTileNamesItsGroupScreenedAsItIsDrawn() throws {
        let lists = try RevealLockListsWorld()
        lists.name([Self.alpha, Self.beta])
        lists.world.seat([Self.alpha, Self.beta], in: .visible)
        lists.assign([:])
        let group = try #require(lists.appState.itemGroupManager.createGroup(name: nil, items: [Self.alpha, Self.beta]))
        let key = GroupFolders.autosaveName(for: group.id)
        let folder = LayoutEditorWorld.item(MenuBarItemTag(namespace: .thaw, title: key, instanceIndex: 0))
        let both = ListFormatter.localizedString(byJoining: ["Alpha", "Beta"])
        #expect(LayoutBarItemView(appState: lists.appState, item: folder).accessibilityLabel() == both)

        // Alpha goes behind the lock while the saved name still names it: the app writes it again a turn later, and the
        // settings process reads it later still.
        lists.assign([Self.alpha.uniqueIdentifier: .hidden])
        Defaults.store.set([key: both], forKey: GroupFolders.labelsKey)
        try #require(folder.displayName == both)
        let tile = LayoutBarItemView(appState: lists.appState, item: folder)
        #expect(tile.accessibilityLabel() == "Beta", "the tile names only what the lock lets through")
        #expect(tile.tooltipController.textNow?() == "Beta", "what its tooltip shows")
    }
}
