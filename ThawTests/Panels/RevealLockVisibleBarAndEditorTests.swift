//
//  RevealLockVisibleBarAndEditorTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Synchronization
import Testing
@testable import Thaw

/// MB-SEC-056, wringer 01#5 and 06#1: a Layout bar draws no tile or stand-in slot for an item behind a lock for its host,
/// and a relock or a move behind a lock clears what still names one: the selection and a reselection waiting, the editor,
/// a held bar, a rename and the icon picker. Bars are built but never put in a window.
@MainActor
@Suite("Reveal lock: Layout bars, selection and editor", .serialized, .scratchDefaults, .timeLimit(.minutes(1)))
struct RevealLockVisibleBarAndEditorTests {
    /// Pal's two items: one assigned to Hidden puts the other, never assigned and drawn in Visible, behind Hidden's lock.
    private static let palHidden = RevealLockListsWorld.item(app: "Pal", "PalHidden")
    private static let palLoose = RevealLockListsWorld.item(app: "Pal", "PalLoose")
    private static let other = RevealLockListsWorld.item(app: "Other", "Other")

    private func visibleBar(in lists: RevealLockListsWorld, selection: LayoutSelectionModel) throws -> (LayoutBarScrollView, LayoutBarContainer) {
        let scrollView = LayoutBarScrollView(appState: lists.appState, section: .visible, selection: selection)
        scrollView.translatesAutoresizingMaskIntoConstraints = true
        scrollView.frame = CGRect(x: 0, y: 0, width: 600, height: 48)
        let container = try #require(scrollView.documentView?.subviews.lazy.compactMap { $0 as? LayoutBarContainer }.first)
        container.rebuildViews()
        return (scrollView, container)
    }

    private func tiles(_ container: LayoutBarContainer) -> [String] {
        container.arrangedViews.compactMap { ($0 as? LayoutBarItemView)?.item.uniqueIdentifier }
    }

    @Test("A Visible bar draws no tile, and a section's bar no stand-in slot, for an item behind a lock")
    func visibleBarAndOpaqueSlotsScreenLockedItems() throws {
        let lists = try RevealLockListsWorld()
        lists.world.seat([Self.palLoose, Self.other], in: .visible)
        lists.assign([Self.palHidden.uniqueIdentifier: .hidden])
        let (scrollView, container) = try visibleBar(in: lists, selection: LayoutSelectionModel { _ in })
        #expect(tiles(container) == [Self.other.uniqueIdentifier], "Pal's loose item is Hidden's while Hidden is locked")

        lists.gate.installSectionGrants(lists.gate.grant(), for: [.hidden])
        container.rebuildViews()
        #expect(Set(tiles(container)) == [Self.palLoose.uniqueIdentifier, Self.other.uniqueIdentifier], "an Unlock draws it")

        // A stand-in slot names its item, so a screened one is never made.
        let assignment = ["com.apple.locked:Locked": MenuBarSectionName.alwaysHidden, "com.apple.open:Open": .alwaysHidden]
        let slots = LayoutBarContainer.opaqueSlots(
            in: .alwaysHidden,
            assignment: assignment,
            live: [],
            isScreened: { $0 == "com.apple.locked:Locked" },
            title: { $0 == "com.apple.locked:Locked" ? "Locked Extra" : "Open Extra" }
        )
        #expect(slots.map(\.title) == ["Open Extra"])
        #expect(slots.map(\.itemIdentifier) == ["com.apple.open:Open"], "a slot knows its item, whose lock its tooltip asks")
        withExtendedLifetime(scrollView) {}
    }

    @Test("A relock clears the selection and a reselection waiting, the editor, a held bar, a rename and the icon picker")
    func relockClearsSelectionEditorHeldBarRenameAndIconPicker() async throws {
        let lists = try RevealLockListsWorld()
        lists.world.seat([Self.palLoose, Self.other], in: .visible)
        lists.world.seat([Self.palHidden], in: .hidden)
        lists.assign([:])
        let selection = LayoutSelectionModel { _ in }

        // A Hidden bar's placeholder takes its items out of the selection and drops a reselection waiting for them.
        let hiddenUnits = [LayoutSelection.Unit(memberIDs: [Self.palHidden.uniqueIdentifier], isSelectable: true)]
        selection.update(hiddenUnits, in: .hidden)
        selection.click(Self.palHidden.uniqueIdentifier, in: .hidden, kind: .replace)
        selection.pruneScreened(in: [.hidden])
        #expect(selection.count == 0)
        // A move into Hidden waits for Hidden's bar to list its items before selecting them again; the placeholder drops it.
        selection.reselect([Self.palHidden.uniqueIdentifier], in: .hidden)
        selection.pruneScreened(in: [.hidden])
        selection.update(hiddenUnits, in: .hidden)
        #expect(selection.count == 0, "no reselection was left waiting for the bar to come back")

        // The editor shows nothing of an item behind a lock for its host.
        selection.update(hiddenUnits, in: .hidden)
        selection.click(Self.palHidden.uniqueIdentifier, in: .hidden, kind: .replace)
        guard case .single = LayoutItemEditor.content(selection: selection, appState: lists.appState) else {
            Issue.record("the editor shows the item before it is behind the lock")
            return
        }
        lists.assign([Self.palHidden.uniqueIdentifier: .hidden])
        guard case .empty = LayoutItemEditor.content(selection: selection, appState: lists.appState) else {
            Issue.record("the editor still shows an item behind the lock")
            return
        }

        // A rename typed before the move behind the lock is dropped, with no undo step.
        let undo = UndoManager()
        LayoutEditUndo.rename(Self.palHidden, to: "Secret", in: nil, gate: lists.gate, undoManager: undo)
        #expect(!undo.canUndo && Self.palHidden.customName == nil)
        LayoutEditUndo.rename(Self.other, to: "Shown", in: nil, gate: lists.gate, undoManager: undo)
        #expect(undo.canUndo, "an item not behind the lock is renamed")
        undo.undo()

        // The icon picker for Pal's loose item closes once the item goes behind the lock, not before.
        lists.assign([:])
        let closed = Mutex(false)
        let follow = ItemIconPicker.closeWhenScreened(Self.palLoose.uniqueIdentifier, for: nil, gate: lists.gate) { closed.withLock { $0 = true } }
        defer { follow.cancel() }
        for _ in 0 ..< 10 { await Task.yield() }
        #expect(!closed.withLock { $0 }, "nothing is screened yet")

        // A bar held by an inspector or a drag thaws and drops the tile once its item is screened.
        let (scrollView, container) = try visibleBar(in: lists, selection: selection)
        #expect(tiles(container).contains(Self.palLoose.uniqueIdentifier))
        // The bar's own observation has started and read the gate once before the bar is held.
        for _ in 0 ..< 20 { await Task.yield() }
        container.acceptsViewUpdates = false
        lists.assign([Self.palHidden.uniqueIdentifier: .hidden])
        await RevealLockFixture.yield { closed.withLock { $0 } && container.acceptsViewUpdates }
        #expect(closed.withLock { $0 }, "the picker closed")
        #expect(container.acceptsViewUpdates, "the held bar thawed")
        #expect(!tiles(container).contains(Self.palLoose.uniqueIdentifier), "and drew without the tile")
        withExtendedLifetime(scrollView) {}
    }

    @Test("A move behind an existing lock reaches every reader of the lock at once and the keyed lists once, a turn later")
    func assignmentMoveBehindALockReachesTheReaders() async throws {
        let lists = try RevealLockListsWorld()
        lists.name([Self.palLoose, Self.other])
        let controller = RebrabSectionController(context: nil, hider: RevealLockListsNoopHider(), defaults: lists.defaults, ownBundleIDs: [])
        lists.appState.menuBarManager.sectionController = controller
        let gate = lists.gate
        let loose = Self.palLoose.uniqueIdentifier
        _ = ExplicitLayoutEdit.perform { controller.setSection(.visible, identifier: Self.other.uniqueIdentifier) }
        await RevealLockFixture.yield { false }
        let before = gate.screeningRevision

        let readerChanged = Mutex(false), keyChanged = Mutex(false)
        withObservationTracking { _ = gate.isScreened(loose) } onChange: { readerChanged.withLock { $0 = true } }
        withObservationTracking { _ = gate.screeningRevision } onChange: { keyChanged.withLock { $0 = true } }
        // No switch and no grant changes: only Pal's other item goes behind the lock.
        _ = ExplicitLayoutEdit.perform { controller.setSection(.hidden, identifier: Self.palHidden.uniqueIdentifier) }
        #expect(readerChanged.withLock { $0 }, "isScreened readers (Profile Preview, the Groups tab, Out of Room) redraw at once")
        #expect(gate.isScreened(loose))
        await RevealLockFixture.yield { keyChanged.withLock { $0 } }
        #expect(keyChanged.withLock { $0 } && gate.screeningRevision == before + 1, "the keyed lists (Search, Hotkeys, labels) once")

        let folded: Set = [Self.palLoose.canonicalIdentifier, Self.other.canonicalIdentifier]
        let names = OutOfRoomSync.names(true, visibleItems: [Self.palLoose, Self.other], folded: folded, appState: lists.appState)
        #expect(names == ["Other"], "Out of Room names nothing behind the lock")
    }
}
