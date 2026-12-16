//
//  LayoutNewItemsMarkerTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

@MainActor
@Suite("New Items after a tile drop", .serialized, .scratchDefaults)
struct LayoutNewItemsMarkerTests {
    private typealias World = LayoutEditorWorld

    @Test("A closed Hidden row keeps New Items in its preview gap across reload, undo and redo", arguments: [false, true])
    func hiddenReorder(spacer: Bool) async throws {
        let a = World.item("A"), b = try spacer ? World.spacer() : World.item("B"), c = World.item("C")
        let bars = try LayoutBarPaddingViewTests.Bars([], sections: [.hidden])
        let state = bars.world.appState, manager = state.itemManager
        let controller = RecordingSectionController()
        state.menuBarManager.sectionController = controller
        manager.positionsDomainAccessCache = (false, .now + .seconds(3600))
        // Keep refresh requests coalesced for the lifetime of this fixture. Only the fixture supplies items.
        try #require(await manager.cacheGate.begin())
        let padding = try bars.padding(.hidden)
        let views = [a, b, c].map { LayoutBarItemView(appState: state, item: $0) }
        let badge = LayoutBarNewItemsBadgeView()
        padding.container.animatesNextLayoutPass = false
        padding.arrangedViews = [views[0], badge, views[1], views[2]]
        manager.updateNewItemsPlacement(section: .hidden, arrangedViews: padding.arrangedViews)
        let before = manager.newItemsPlacement
        #expect(before.anchorIdentifier == b.canonicalIdentifier)
        views[1].dragStartSectionOrder = [a, b, c]
        bars.window.layoutIfNeeded()
        let drag = BarDrag(source: views[1], location: bars.point(on: views[2]))
        try #require(padding.draggingEntered(drag) == .move)
        try #require(padding.arrangedViews == [views[0], badge, views[2], views[1]])
        #expect(manager.newItemsPlacement == before)

        let history = state.layoutUndo
        history.groupsByEvent = false
        history.beginUndoGrouping()
        let landed = padding.performDragOperation(drag)
        history.endUndoGrouping()
        try #require(landed)
        let reordered = [a, c, b].map(\.uniqueIdentifier)
        #expect(controller.sectionOrderCalls.last?.1 == reordered)
        manager.loadNewItemsPlacementPreference()
        #expect(manager.newItemsPlacement.anchorIdentifier == c.canonicalIdentifier)
        #expect(manager.newItemsBadgeIndex(in: .hidden, itemIdentifiers: reordered) == 1)
        history.undo()
        #expect(manager.newItemsPlacement == before)
        #expect(controller.sectionOrderCalls.last?.1 == [a, b, c].map(\.uniqueIdentifier))
        #expect(!history.canUndo)
        history.redo()
        #expect(manager.newItemsBadgeIndex(in: .hidden, itemIdentifiers: reordered) == 1)
        #expect(controller.sectionOrderCalls.last?.1 == reordered)
    }

    @Test("A departure anchors to the next surviving item, the last one, or the empty row", arguments: [0, 1, 2])
    func sourceNeighbours(survivors: Int) throws {
        let bars = try LayoutBarPaddingViewTests.Bars([], sections: [.visible, .hidden])
        let state = bars.world.appState, manager = state.itemManager
        let source = try bars.container(.hidden), target = try bars.container(.visible)
        let a = World.item("A"), b = World.item("B"), c = World.item("C")
        let before = MenuBarItemManager.NewItemsPlacement(sectionKey: "hidden", anchorIdentifier: b.canonicalIdentifier, relation: .leftOfAnchor)
        manager.applyNewItemsPlacement(before)
        source.arrangedViews = [LayoutBarNewItemsBadgeView(), LayoutBarItemView(appState: state, item: b)]
        if survivors > 0 { source.arrangedViews.insert(LayoutBarItemView(appState: state, item: a), at: 0) }
        if survivors > 1 { source.arrangedViews.append(LayoutBarItemView(appState: state, item: c)) }
        let marker = try #require(LayoutNewItemsMarker.capture(from: source, to: target, moving: [b]))
        source.arrangedViews = []
        #expect(manager.newItemsPlacement == before)
        let inverse = try #require(marker.apply(to: state))
        let expected: [String?] = [nil, a.canonicalIdentifier, c.canonicalIdentifier]
        #expect(manager.newItemsPlacement.anchorIdentifier == expected[survivors])
        #expect(manager.newItemsPlacement.sectionKey == "hidden")
        let relations: [MenuBarItemManager.NewItemsPlacement.Relation] = [.sectionDefault, .rightOfAnchor, .leftOfAnchor]
        #expect(manager.newItemsPlacement.relation == relations[survivors])
        inverse.apply(to: state)
        #expect(manager.newItemsPlacement == before)
    }

    @Test("A cross-section drop updates the target's marker only after the controller accepts it", arguments: [false, true])
    func crossSection(refused: Bool) async throws {
        let world = try FolderRestoreWorld()
        let state = world.appState, manager = state.itemManager
        manager.positionsDomainAccessCache = (false, .now + .seconds(3600))
        let a = World.item("A"), b = World.item("B"), c = World.item("C")
        world.run([a, b, c])
        world.place(.visible, b)
        world.place(.hidden, a, c)
        let source = LayoutBarContainer(appState: state, section: .visible)
        let target = LayoutBarContainer(appState: state, section: .hidden)
        let views = [a, b, c].map { LayoutBarItemView(appState: state, item: $0) }
        let badge = LayoutBarNewItemsBadgeView()
        manager.updateNewItemsPlacement(section: .hidden, arrangedViews: [views[0], badge, views[2]])
        let before = manager.newItemsPlacement
        target.arrangedViews = [views[0], badge, views[1], views[2]]
        let marker = try #require(LayoutNewItemsMarker.capture(from: source, to: target, moving: [b]))
        target.rebuildViews()
        world.context.refusesMoves = refused

        world.undoManager.groupsByEvent = true
        let landed = ExplicitLayoutEdit.perform {
            LayoutBarPaddingView.commitCrossSectionItemDrop(
                b,
                members: [b],
                from: .visible,
                to: .hidden,
                orderedAs: [a, b, c],
                controller: world.controller,
                appState: state,
                marker: marker
            )
        }
        #expect(landed != refused)
        #expect(manager.newItemsPlacement.anchorIdentifier == (refused ? before.anchorIdentifier : b.canonicalIdentifier))
        if world.undoManager.groupingLevel > 0 { world.undoManager.endUndoGrouping() }
        #expect(world.undoManager.canUndo != refused)
        guard landed else { return }
        world.undoManager.groupsByEvent = false
        await MenuBarSearchItemActions.$cacheRefreshOverride.withValue({}, operation: {
            await MenuBarSearchItemActions.$resultsForTesting.withValue(MenuBarSearchItemActions.MoveResultRecord()) {
                await world.awaitingLayoutTasks { world.undoManager.undo() }
                #expect(manager.newItemsPlacement == before)
                #expect(world.section(b) == .visible)
                await world.awaitingLayoutTasks { world.undoManager.redo() }
                #expect(manager.newItemsPlacement.anchorIdentifier == b.canonicalIdentifier)
                #expect(world.section(b) == .hidden)
            }
        })
    }

    @Test("A stale preview cannot replace a newer marker or write after the host relocks")
    func staleCapture() async throws {
        let id = UUID(), selection = LayoutSelectionModel(announce: { _ in })
        selection.presentationID = id
        let bars = try LayoutBarPaddingViewTests.Bars([], sections: [.hidden], selection: selection)
        let state = bars.world.appState, manager = state.itemManager
        let script = RevealLockScript()
        script.outcomes = [.granted]
        let gate = try RevealLockFixture.gate(script, RevealLockClock(), RevealLockFixture.defaults(), locking: [.hidden])
        state.menuBarManager.revealGate = gate
        gate.attach(state.menuBarManager)
        gate.presentationOpened(id)
        await gate.unlockForPresentation([.hidden], presentationID: id)
        try #require(!gate.isLocked(.hidden, for: id))
        try #require(gate.isLocked(.hidden, for: nil))
        let row = try bars.container(.hidden)
        let a = LayoutBarItemView(appState: state, item: World.item("A")), badge = LayoutBarNewItemsBadgeView()
        manager.updateNewItemsPlacement(section: .hidden, arrangedViews: [badge, a])
        let before = manager.newItemsPlacement
        row.arrangedViews = [a, badge]
        let marker = try #require(LayoutNewItemsMarker.capture(from: row, to: row, moving: [a.item]))
        let inverse = try #require(marker.apply(to: state))
        #expect(manager.newItemsPlacement.relation == .rightOfAnchor)
        inverse.apply(to: state)
        manager.updateNewItemsPlacement(section: .visible, arrangedViews: [])
        #expect(marker.apply(to: state) == nil)
        #expect(manager.effectiveNewItemsSection == .visible)
        manager.applyNewItemsPlacement(before)
        let profileID = state.profileManager.activeProfileID
        state.profileManager.activeProfileID = UUID()
        #expect(marker.apply(to: state) == nil)
        state.profileManager.activeProfileID = profileID
        gate.presentationClosed(id)
        #expect(marker.apply(to: state) == nil)
        #expect(manager.newItemsPlacement == before)
    }

    @Test("Moving a group by its handle leaves New Items next to the first remaining neighbour")
    func groupHandle() async throws {
        let bars = try LayoutBarPaddingViewTests.Bars([], sections: [.hidden])
        let state = bars.world.appState, manager = state.itemManager
        let controller = RecordingSectionController()
        state.menuBarManager.sectionController = controller
        manager.positionsDomainAccessCache = (false, .now + .seconds(3600))
        try #require(await manager.cacheGate.begin())
        let padding = try bars.padding(.hidden)
        let items = ["A", "B", "C", "D"].map(World.item)
        let views = items.map { LayoutBarItemView(appState: state, item: $0) }
        let badge = LayoutBarNewItemsBadgeView()
        padding.container.animatesNextLayoutPass = false
        padding.arrangedViews = [views[0], badge, views[1], views[2], views[3]]
        manager.updateNewItemsPlacement(section: .hidden, arrangedViews: padding.arrangedViews)
        bars.window.layoutIfNeeded()
        let handle = LayoutBarGroupHandleView(
            sourceContainer: padding.container,
            sourceSection: .hidden,
            memberIdentifiers: [items[1], items[2]].map(\.uniqueIdentifier)
        )
        handle.dragStartSectionOrder = items
        let point = views[3].convert(NSPoint(x: views[3].bounds.maxX, y: views[3].bounds.midY), to: nil)
        let drag = BarDrag(source: handle, location: point)
        let history = state.layoutUndo
        history.groupsByEvent = false
        history.beginUndoGrouping()
        let landed = padding.performDragOperation(drag)
        history.endUndoGrouping()
        try #require(landed)
        let reordered = [items[0], items[3], items[1], items[2]].map(\.uniqueIdentifier)
        #expect(controller.sectionOrderCalls.last?.1 == reordered)
        #expect(manager.newItemsBadgeIndex(in: .hidden, itemIdentifiers: reordered) == 1)
        history.undo()
        #expect(manager.newItemsPlacement.anchorIdentifier == items[1].canonicalIdentifier)
        history.redo()
        #expect(manager.newItemsPlacement.anchorIdentifier == items[3].canonicalIdentifier)
    }
}
