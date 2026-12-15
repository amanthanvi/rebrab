//
//  LayoutForeignDragValidationTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// A drag as a Layout drop target sees it: a source, a spot and a pasteboard. No real drag, window or key.
@MainActor
private final class StubDrag: NSObject, NSDraggingInfo {
    let draggingSource: Any?
    let draggingLocation: NSPoint
    let draggingPasteboard: NSPasteboard
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1

    init(source: Any?, location: NSPoint = .zero, pasteboard: NSPasteboard) {
        draggingSource = source
        draggingLocation = location
        draggingPasteboard = pasteboard
    }

    var draggingDestinationWindow: NSWindow? {
        nil
    }

    var draggingSourceOperationMask: NSDragOperation {
        .move
    }

    var draggedImageLocation: NSPoint {
        draggingLocation
    }

    var draggedImage: NSImage? {
        nil
    }

    var draggingSequenceNumber: Int {
        1
    }

    var springLoadingHighlight: NSSpringLoadingHighlight {
        .none
    }

    func slideDraggedImage(to _: NSPoint) { /* The targets never slide the image. */ }

    func enumerateDraggingItems(
        options _: NSDraggingItemEnumerationOptions = [],
        for _: NSView?,
        classes _: [AnyClass],
        searchOptions _: [NSPasteboard.ReadingOptionKey: Any] = [:],
        using _: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) { /* The targets read the pasteboard, not the dragging items. */ }

    func resetSpringLoading() { /* Not spring-loaded. */ }
}

/// An item provider that answers a read at once, on the caller's thread, with what it was given.
private final class ImmediateProvider: NSItemProvider, @unchecked Sendable {
    private let data: Data?
    private let error: (any Error)?

    init(_ typeIdentifier: String, _ data: Data?, error: (any Error)?) {
        self.data = data
        self.error = error
        super.init()
        registerDataRepresentation(forTypeIdentifier: typeIdentifier, visibility: .ownProcess) { _ in nil }
    }

    override func loadDataRepresentation(
        forTypeIdentifier _: String,
        completionHandler: @escaping @Sendable (Data?, (any Error)?) -> Void
    ) -> Progress {
        completionHandler(data, error)
        return Progress()
    }
}

/// A clock the tests move by hand.
@MainActor
private final class StepClock {
    private(set) var instant = ContinuousClock.now

    func advance(_ duration: Duration) {
        instant = instant.advanced(by: duration)
    }
}

/// Layout drags carry a one-use token for their exact items, and every drop target takes the items from the token
/// alone (06#4, Q4=A): a drag from another selection model, another process or an old drop moves nothing.
@MainActor
@Suite("Layout foreign drag validation", .serialized, .scratchDefaults)
struct LayoutForeignDragValidationTests {
    private typealias World = LayoutEditorWorld

    /// One bar with a selection model, never in a window. A bar built sharing another is that host's bar for another
    /// section: same app state, same selection.
    @MainActor
    private final class Bar {
        let world: World
        let selection: LayoutSelectionModel
        let scrollView: LayoutBarScrollView
        let container: LayoutBarContainer
        var commands = [LayoutBatchMove]()

        init(_ items: [MenuBarItem], section: MenuBarSection.Name = .visible, sessions: LayoutDragSessionRegistry, sharing host: Bar? = nil) throws {
            let world = host?.world ?? World()
            world.seat(items, in: section)
            let selection = host?.selection ?? LayoutSelectionModel { _ in }
            let scrollView = LayoutBarScrollView(appState: world.appState, section: section, selection: selection)
            scrollView.translatesAutoresizingMaskIntoConstraints = true
            scrollView.frame = CGRect(x: 0, y: 0, width: 600, height: 48)
            scrollView.dragSessions = sessions
            self.world = world
            self.selection = selection
            self.scrollView = scrollView
            self.container = try #require(scrollView.documentView?.subviews.lazy.compactMap { $0 as? LayoutBarContainer }.first)
            container.rebuildViews()
            container.syncSelection()
            scrollView.layoutSubtreeIfNeeded()
            guard host == nil else { return }
            selection.makeMover = { [weak self] _ in
                { [weak self] command in
                    self?.commands.append(command)
                    return .refused(.moveRefused)
                }
            }
        }

        func view(_ item: MenuBarItem) throws -> LayoutBarItemView {
            try #require(scrollView.arrangedViews.lazy.compactMap { $0 as? LayoutBarItemView }.first { $0.item.tag == item.tag })
        }

        func padding() throws -> LayoutBarPaddingView {
            try #require(scrollView.documentView as? LayoutBarPaddingView)
        }

        func point(on view: NSView) -> NSPoint {
            view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        }

        /// Selects items in the model, as clicks on their tiles would.
        func select(_ items: [MenuBarItem]) {
            selection.select(items.map(\.uniqueIdentifier))
        }

        /// The token a drag of the selection from this bar writes on each of its markers.
        func startDrag(from item: MenuBarItem) throws -> Data {
            let markers = try scrollView.selectionDraggingItems(from: view(item)).map { try #require($0.item as? NSPasteboardItem) }
            let payloads = Set(markers.compactMap { $0.data(forType: .layoutBarSelection) })
            try #require(payloads.count == 1, "every marker carries the one token")
            return try #require(payloads.first)
        }

        /// AppKit's end of the bar's drag session.
        func endDrag() {
            scrollView.draggingSession(NSDraggingSession(), endedAt: .zero, operation: .move)
        }

        func settle(until done: () -> Bool = { false }) async {
            for _ in 0 ..< 100 where !done() {
                await Task.yield()
            }
        }
    }

    /// A pasteboard of the test's own, holding payload as the Layout drag type when given.
    private static func pasteboard(_ payload: Data? = nil) -> NSPasteboard {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("LayoutForeignDragValidationTests.\(UUID().uuidString)"))
        pasteboard.clearContents()
        if let payload {
            pasteboard.setData(payload, forType: .layoutBarSelection)
        }
        return pasteboard
    }

    private static func selection(_ ids: [String], in section: MenuBarSectionName = .visible) -> LayoutSelectionModel {
        let selection = LayoutSelectionModel { _ in }
        selection.update(ids.map { LayoutSelection.Unit(memberIDs: [$0], isSelectable: true) }, in: section)
        return selection
    }

    private static let target = LayoutEditTarget.DropIdentity(displayID: 1, spaceID: 1)

    /// Runs the list's deferred drop of payload into selection; the items it would move, or nil when it moves nothing.
    private static func listDrop(
        _ payload: Data,
        into selection: LayoutSelectionModel,
        sessions: LayoutDragSessionRegistry,
        beforeMouseUp: @MainActor () -> Void = { /* Nothing changes before the mouse-up. */ },
        editableTarget: @MainActor () -> LayoutEditTarget.DropIdentity? = { target }
    ) async -> [String]? {
        var dropped: [String]?
        await LayoutItemListDrop.finish(
            payload, selection: selection, acceptedOn: target, editableTarget: editableTarget, waitForMouseUp: beforeMouseUp, sessions: sessions, appState: nil
        ) { dropped = $0 }
        return dropped
    }

    // MARK: The list

    @Test("A list drop refuses a foreign payload, a failed read, empty data and a token already used")
    func listDropRejectsForeignPayloadFailedReadEmptyDataAndConsumedToken() async throws {
        let sessions = LayoutDragSessionRegistry()
        let selection = Self.selection(["A", "B"])
        let other = Self.selection(["A", "B"])
        let payload = try #require(sessions.begin(["B", "A"], from: selection))
        let live = try #require(LayoutDragSessionRegistry.decode(payload))

        let foreign = [
            Data("A\nB".utf8), Data(), LayoutDragSessionRegistry.encode(UUID()), Data([0xFF]),
            Data("rebrab-drag-v2:\(live.uuidString)".utf8), Data(live.uuidString.utf8),
        ]
        for data in foreign {
            #expect(await Self.listDrop(data, into: selection, sessions: sessions) == nil, "IDs, no data, a token this process never made, or another format")
        }
        let elsewhere = try #require(sessions.begin(["A", "B"], from: other))
        #expect(await Self.listDrop(elsewhere, into: selection, sessions: sessions) == nil, "a drag from another Layout host's selection")

        // A read that failed hands nothing over, even with a live token; a good one lands, once.
        var dropped = [[String]]()
        let failed = LayoutItemListDrop.deliver(
            payload, error: CocoaError(.fileReadUnknown), selection: selection, acceptedOn: Self.target, editableTarget: { Self.target }, sessions: sessions, appState: nil
        ) { dropped.append($0) }
        #expect(failed == nil)
        await failed?.value
        #expect(LayoutItemListDrop.deliver(nil, error: nil, selection: selection, acceptedOn: Self.target, editableTarget: { Self.target }, sessions: sessions, appState: nil) { dropped.append($0) } == nil)
        for _ in 0 ..< 2 {
            await LayoutItemListDrop.deliver(
                payload, error: nil, selection: selection, acceptedOn: Self.target, editableTarget: { Self.target }, sessions: sessions, appState: nil
            ) { dropped.append($0) }?.value
        }
        #expect(dropped == [["B", "A"]], "the good read moved the drag's items, and its replay nothing")
    }

    @Test("A list drop through its provider hands over a good read, and nothing from a read that failed")
    func listLoadDeliversGoodReadsOnly() async throws {
        let sessions = LayoutDragSessionRegistry()
        let selection = Self.selection(["A", "B"])
        let failedToken = try #require(sessions.begin(["A"], from: selection))
        let goodToken = try #require(sessions.begin(["B"], from: selection))
        let type = LayoutItemListDrop.type.identifier
        var dropped = [[String]]()
        let failed = ImmediateProvider(type, failedToken, error: CocoaError(.fileReadUnknown))
        let good = ImmediateProvider(type, goodToken, error: nil)

        #expect(LayoutItemListDrop.load([failed], selection: selection, editableTarget: { Self.target }, sessions: sessions, appState: nil) { dropped.append($0) })
        #expect(LayoutItemListDrop.load([good], selection: selection, editableTarget: { Self.target }, sessions: sessions, appState: nil) { dropped.append($0) })
        for _ in 0 ..< 200 where dropped.isEmpty {
            await Task.yield()
        }
        for _ in 0 ..< 20 {
            await Task.yield()
        }
        #expect(dropped == [["B"]], "the good read's items, and nothing from the one that failed")
    }

    @Test("A list drop moves nothing when the items' groups change, one disappears or the list loses its bar before the drop lands", arguments: [
        "regrouped", "itemGone", "targetLost", "selectionOnly",
    ])
    func listDropRejectsWhenSelectionUnitsChangedOrItemDisappearedOrWindowRelockedBeforeProviderFinishes(change: String) async throws {
        let sessions = LayoutDragSessionRegistry()
        let selection = Self.selection(["A", "B", "C"])
        selection.select(["A", "B"])
        let payload = try #require(sessions.begin(selection.orderedItemIDs, from: selection))
        var editable: LayoutEditTarget.DropIdentity? = Self.target

        let dropped = await Self.listDrop(payload, into: selection, sessions: sessions, beforeMouseUp: {
            switch change {
            case "regrouped":
                selection.update([.init(memberIDs: ["A", "C"], isSelectable: true), .init(memberIDs: ["B"], isSelectable: true)], in: .visible)
            case "itemGone":
                selection.update([.init(memberIDs: ["A"], isSelectable: true), .init(memberIDs: ["C"], isSelectable: true)], in: .visible)
            case "targetLost":
                // #419's check: the window closed, or no longer edits the bar the drop was accepted on.
                editable = nil
            default:
                selection.select(["C"])
            }
        }, editableTarget: { editable })

        if change == "selectionOnly" {
            #expect(dropped == ["A", "B"], "the drag's own items, not the selection as it is now")
        } else {
            #expect(dropped == nil)
        }
    }

    @Test("A drag whose host relocks before the drop lands moves nothing, from the list or a bar, and asks for nothing", arguments: [
        "list", "bar",
    ])
    func relockMidDragMovesNothingAndAsksForNothing(route: String) async throws {
        let script = RevealLockScript(), clock = RevealLockClock()
        let defaults = try RevealLockFixture.defaults()
        let gate = RevealLockFixture.gate(script, clock, defaults, locking: [.hidden])
        let secret = World.item("Secret"), shown = World.item("Shown")
        RevealLockFixture.assign([secret.uniqueIdentifier: .hidden, shown.uniqueIdentifier: .visible], in: defaults)
        let host = UUID()
        gate.presentationOpened(host)
        await LayoutBarLockedPlaceholder.unlock([.hidden], gate: gate, presentationID: host, remote: nil)
        try #require(script.asked == 1)

        let sessions = LayoutDragSessionRegistry()
        let visible = try Bar([shown], sessions: sessions)
        // The bars and the editor's snapshot list items by the section controller's assignments.
        let controller = RecordingSectionController()
        controller.itemSections = [secret.uniqueIdentifier: .hidden, shown.uniqueIdentifier: .visible]
        visible.world.appState.menuBarManager.sectionController = controller
        let hidden = try Bar([secret], section: .hidden, sessions: sessions, sharing: visible)
        visible.selection.presentationID = host
        var commits = [Bool]()
        // What the section controller's commit asks the gate, in the scope the move runs in.
        let commit: LayoutSelectionModel.Mover = { command in
            commits.append(gate.allowsMove(command.itemIDs, to: command.section))
            return .refused(.moveRefused)
        }
        visible.selection.makeMover = { _ in commit }

        for relocks in [false, true] {
            hidden.select([secret])
            let payload = try hidden.startDrag(from: secret)
            if route == "list" {
                await LayoutItemListDrop.finish(
                    payload, selection: visible.selection, acceptedOn: Self.target, editableTarget: { Self.target },
                    waitForMouseUp: { if relocks { gate.relock() } }, sessions: sessions, appState: visible.world.appState
                ) { ids in
                    await LayoutItemListDrop.move(ids, to: .init(section: .visible), selection: visible.selection, appState: visible.world.appState, onMoved: { _ in }, commit: commit)
                }
            } else {
                let pasteboard = Self.pasteboard(payload)
                defer { pasteboard.releaseGlobally() }
                let drop = StubDrag(source: hidden.scrollView, pasteboard: pasteboard)
                try #require(visible.scrollView.draggingEntered(drop) == .move)
                if relocks {
                    gate.relock()
                }
                #expect(visible.scrollView.performDragOperation(drop))
                await visible.settle { commits.count == (relocks ? 2 : 1) }
            }
        }
        #expect(commits == [true, false], "the host's Unlock let the first drag through; the relock stops the second at the commit")
        #expect(script.asked == 1, "and nothing asked again")
    }

    @Test("A drag of a list row that can't be selected carries nothing")
    func unselectableRowCarriesNothing() {
        let selection = LayoutSelectionModel { _ in }
        selection.update(
            [.init(memberIDs: ["A"], isSelectable: true), .init(memberIDs: ["B"], isSelectable: true), .init(memberIDs: ["X"], isSelectable: false)],
            in: .visible
        )
        selection.select(["A", "B"])
        let sessions = LayoutDragSessionRegistry()

        let provider = LayoutItemListDrop.provider(for: "X", in: .visible, selection: selection, sessions: sessions)
        #expect(!provider.hasItemConformingToTypeIdentifier(LayoutItemListDrop.type.identifier), "nothing to drop")
        #expect(!selection.contains("X"))
        #expect(!LayoutItemListDrop.load([provider], selection: selection, editableTarget: { Self.target }, sessions: sessions, appState: nil) { _ in
            Issue.record("A drag of an unselectable row moved something")
        })
    }

    // MARK: The bars

    @Test("A bar drop checks the drag again and moves exactly the dragged items, not the selection as it is now")
    func nativeBarPerformRevalidatesAndMovesExactDraggedIDsNotChangedSelection() async throws {
        let items = ["Alpha", "Beta", "Gamma"].map(World.item)
        let ids = items.map(\.uniqueIdentifier)
        let bar = try Bar(items, sessions: LayoutDragSessionRegistry())
        bar.select([items[1], items[2]])
        let payload = try bar.startDrag(from: items[1])
        let pasteboard = Self.pasteboard(payload)
        defer { pasteboard.releaseGlobally() }
        let drop = StubDrag(source: bar.scrollView, pasteboard: pasteboard)

        bar.select([items[0]])
        #expect(bar.scrollView.draggingEntered(drop) == .move)
        #expect(bar.scrollView.performDragOperation(drop))
        await bar.settle { !bar.commands.isEmpty }
        #expect(bar.commands.map(\.itemIDs) == [[ids[1], ids[2]]])
        #expect(!bar.scrollView.performDragOperation(drop), "the token is used up")

        // Taken over the bar, then regrouped before the drop: the drop checks again and refuses.
        bar.select([items[1], items[2]])
        let regrouped = try bar.startDrag(from: items[1])
        pasteboard.clearContents()
        pasteboard.setData(regrouped, forType: .layoutBarSelection)
        #expect(bar.scrollView.draggingEntered(drop) == .move)
        bar.selection.update([.init(memberIDs: [ids[0], ids[1]], isSelectable: true), .init(memberIDs: [ids[2]], isSelectable: true)], in: .visible)
        #expect(!bar.scrollView.performDragOperation(drop))
        await bar.settle()
        #expect(bar.commands.count == 1)
    }

    @Test("A bar takes a selection drag only from the bar that made its token, for its own selection")
    func nativeBarRefusesSourceOutsideItsSelection() async throws {
        let sessions = LayoutDragSessionRegistry()
        let items = ["Alpha", "Beta"].map(World.item)
        let bar = try Bar(items, sessions: sessions)
        let sibling = try Bar([], section: .hidden, sessions: sessions, sharing: bar)
        let other = try Bar(items, sessions: sessions)
        bar.select(items)
        other.select(items)
        let mine = try bar.startDrag(from: items[0])
        let theirs = try other.startDrag(from: items[0])
        let listToken = try #require(sessions.begin(items.map(\.uniqueIdentifier), from: bar.selection))

        let refused: [(source: Any?, payload: Data)] = [
            (other.scrollView, mine), (nil, mine), (bar.container, mine), (bar.scrollView, theirs), (sibling.scrollView, mine), (nil, listToken),
        ]
        for drag in refused {
            let pasteboard = Self.pasteboard(drag.payload)
            defer { pasteboard.releaseGlobally() }
            let drop = StubDrag(source: drag.source, pasteboard: pasteboard)
            #expect(bar.scrollView.draggingEntered(drop) == [])
            #expect(!bar.scrollView.performDragOperation(drop))
        }
        await bar.settle()
        #expect(bar.commands.isEmpty)
        #expect(sessions.peek(mine, into: bar.selection, source: .seen(bar.scrollView)) == items.map(\.uniqueIdentifier), "refused drops leave the token alone")
    }

    @Test("A bar's selection drag offers other apps and the Settings process no operation")
    func barDragOffersNothingOutsideTheApp() throws {
        let bar = try Bar([World.item("Alpha")], sessions: LayoutDragSessionRegistry())
        let session = NSDraggingSession()
        #expect(bar.scrollView.draggingSession(session, sourceOperationMaskFor: .outsideApplication) == [])
        #expect(bar.scrollView.draggingSession(session, sourceOperationMaskFor: .withinApplication) == .move)
    }

    @Test("A bar refuses a tile or group handle from another selection's bar, and a drag from outside, before it freezes")
    func paddingViewRefusesDragsFromOutsideItsSelectionBeforeFreezing() throws {
        let sessions = LayoutDragSessionRegistry()
        let items = ["Alpha", "Beta"].map(World.item)
        let bar = try Bar(items, sessions: sessions)
        let other = try Bar(items, sessions: sessions)
        let padding = try bar.padding()
        let pasteboard = Self.pasteboard()
        defer { pasteboard.releaseGlobally() }
        pasteboard.setData(Data(), forType: .layoutBarItem)
        let foreignTile = try other.view(items[0])
        let foreignHandle = LayoutBarGroupHandleView(sourceContainer: other.container, sourceSection: .visible, memberIdentifiers: [])
        let location = try bar.point(on: bar.view(items[1]))
        // The other view's own drag froze its bar and noted where its tile started.
        foreignTile.oldContainerInfo = (other.container, 0)
        other.container.acceptsViewUpdates = false
        defer {
            foreignTile.oldContainerInfo = nil
            other.container.acceptsViewUpdates = true
        }

        for source in [foreignTile as Any?, foreignHandle, nil] {
            let drag = StubDrag(source: source, location: location, pasteboard: pasteboard)
            #expect(padding.draggingEntered(drag) == [])
            #expect(bar.container.acceptsViewUpdates, "nothing froze")
            #expect(padding.draggingUpdated(drag) == [])
            padding.draggingExited(drag)
            #expect(!padding.performDragOperation(drag))
            padding.draggingEnded(drag)
            #expect(bar.container.acceptsViewUpdates)
        }
        #expect(foreignTile.superview === other.container, "the other view's tile never left its bar")
        #expect(foreignTile.oldContainerInfo?.container === other.container, "its drag's own record is untouched")
        #expect(!other.container.acceptsViewUpdates, "and its bar stays frozen for its own drag")

        // A tile of this selection's own still drags here: the bar freezes for it, and thaws when the drag ends.
        let own = try StubDrag(source: bar.view(items[0]), location: location, pasteboard: pasteboard)
        #expect(padding.draggingEntered(own) == .move)
        #expect(!bar.container.acceptsViewUpdates)
        padding.draggingEnded(own)
        #expect(bar.container.acceptsViewUpdates)
    }

    @Test("Undo of a bar drop puts back the dragged items, not the selection as it was at the drop")
    func barDropUndoRestoresTheDraggedItems() async throws {
        let world = try FolderRestoreWorld()
        let alpha = FolderRestoreWorld.item("Alpha", "A"), beta = FolderRestoreWorld.item("Beta", "B")
        let gamma = FolderRestoreWorld.item("Gamma", "G")
        world.run([alpha, beta, gamma])
        world.place(.visible, alpha, beta, gamma)
        let sessions = LayoutDragSessionRegistry()
        let selection = LayoutSelectionModel { _ in }
        func bar(_ section: MenuBarSection.Name) throws -> LayoutBarScrollView {
            let bar = LayoutBarScrollView(appState: world.appState, section: section, selection: selection)
            bar.translatesAutoresizingMaskIntoConstraints = true
            bar.frame = CGRect(x: 0, y: 0, width: 600, height: 48)
            bar.dragSessions = sessions
            let container = try #require(bar.documentView?.subviews.lazy.compactMap { $0 as? LayoutBarContainer }.first)
            container.rebuildViews()
            container.syncSelection()
            return bar
        }
        let visible = try bar(.visible), hidden = try bar(.hidden)
        // The drop lands as the executor's would: the record and the bars follow it.
        selection.makeMover = { appState in
            { command in
                guard let plan = try? command.plan(in: LayoutBatchMoveExecutor.snapshot(appState: appState)).get() else {
                    return .refused(.moveRefused)
                }
                world.place(command.section, alpha, beta)
                world.world.seat([gamma], in: .visible)
                world.world.seat([alpha, beta], in: .hidden)
                return .moved(plan)
            }
        }
        selection.select([alpha, beta].map(\.uniqueIdentifier))
        let tile = try #require(visible.arrangedViews.lazy.compactMap { $0 as? LayoutBarItemView }.first { $0.item.tag == alpha.tag })
        let marker = try #require(visible.selectionDraggingItems(from: tile).first?.item as? NSPasteboardItem)
        let pasteboard = Self.pasteboard(marker.data(forType: .layoutBarSelection))
        defer { pasteboard.releaseGlobally() }
        // The selection changes while the drag runs.
        selection.select([gamma.uniqueIdentifier])
        let drop = StubDrag(source: visible, pasteboard: pasteboard)
        #expect(hidden.draggingEntered(drop) == .move)
        #expect(hidden.performDragOperation(drop))
        await world.settle { world.undoManager.canUndo }
        try #require(world.section(alpha) == .hidden && world.section(beta) == .hidden)

        await world.awaitingLayoutTasks { world.undoManager.undo() }
        #expect(world.section(alpha) == .visible && world.section(beta) == .visible, "the dragged items went back")
        #expect(world.section(gamma) == .visible)
    }

    @Test("Undo of a drag puts back the dragged items' groups, not the selection's")
    func restoringMovesFollowTheDraggedItems() {
        let selection = LayoutSelectionModel { _ in }
        selection.update(
            [.init(memberIDs: ["a"], isSelectable: true), .init(memberIDs: ["b", "c"], isSelectable: true), .init(memberIDs: ["d"], isSelectable: true)],
            in: .visible
        )
        selection.select(["d"])
        #expect(selection.restoringMoves(of: ["b"]) == [LayoutBatchMove(itemIDs: ["b", "c"], section: .visible, placement: .after("a"))])
        #expect(selection.restoringMoves() == [LayoutBatchMove(itemIDs: ["d"], section: .visible, placement: .after("c"))])
    }

    // MARK: The Groups tab

    @Test("A group row refuses foreign and other selections' drags, and a drop it takes still isn't a move")
    func groupDropTargetRejectsForeignAndCrossSelectionModelDragsAndReturnsFalseOnValidDrop() throws {
        let sessions = LayoutDragSessionRegistry()
        let items = ["Alpha", "Beta"].map(World.item)
        let ids = items.map(\.uniqueIdentifier)
        let bar = try Bar(items, sessions: sessions)
        let other = try Bar(items, sessions: sessions)
        let host = UUID()
        bar.selection.presentationID = host
        let view = LayoutGroupDropTarget.DropView()
        view.selection = bar.selection
        view.dragSessions = sessions
        var targeted = [Bool](), dropped = [[String]](), hosts = [UUID?]()
        view.setTargeted = { targeted.append($0) }
        view.perform = {
            dropped.append($0)
            hosts.append(RevealLockPresentationScope.activeID)
        }
        other.select(items)
        let theirs = try other.startDrag(from: items[0])
        bar.select(items)
        let mine = try bar.startDrag(from: items[0])
        let listToken = try #require(sessions.begin([ids[0]], from: bar.selection))

        let foreign: [(source: Any?, payload: Data?)] = [
            (nil, Data("\(ids[0])".utf8)),
            (nil, nil),
            (nil, theirs),
            (try other.view(items[0]), nil),
            (nil, mine),
            (other.scrollView, listToken),
        ]
        for drag in foreign {
            let pasteboard = Self.pasteboard(drag.payload)
            defer { pasteboard.releaseGlobally() }
            if drag.payload == nil {
                pasteboard.setData(Data(), forType: .layoutBarItem)
            }
            let stub = StubDrag(source: drag.source, pasteboard: pasteboard)
            #expect(view.draggingEntered(stub) == [])
            #expect(!view.performDragOperation(stub))
        }
        #expect(dropped.isEmpty)
        #expect(!targeted.contains(true), "no foreign drag lights the row")

        // This selection's own: a tile from one of its bars, its bar's token from that bar, and the list's token.
        let tilePasteboard = Self.pasteboard()
        defer { tilePasteboard.releaseGlobally() }
        tilePasteboard.setData(Data(), forType: .layoutBarItem)
        let tile = StubDrag(source: try bar.view(items[1]), pasteboard: tilePasteboard)
        #expect(view.draggingEntered(tile) == .move)
        #expect(!view.performDragOperation(tile), "the bars put the items back themselves, so this is never a move")

        let barPasteboard = Self.pasteboard(mine)
        defer { barPasteboard.releaseGlobally() }
        let barDrag = StubDrag(source: bar.scrollView, pasteboard: barPasteboard)
        #expect(view.draggingEntered(barDrag) == .move)
        #expect(!view.performDragOperation(barDrag))
        #expect(!view.performDragOperation(barDrag))

        let listPasteboard = Self.pasteboard(listToken)
        defer { listPasteboard.releaseGlobally() }
        #expect(!view.performDragOperation(StubDrag(source: nil, pasteboard: listPasteboard)), "the list's token is this process's alone")

        #expect(dropped == [[ids[1]], ids, [ids[0]]], "each drag's items, a token's once")
        #expect(hosts == [host, host, host], "joined in the selection's own host")
        #expect(sessions.peek(theirs, into: other.selection, source: .seen(other.scrollView)) != nil, "a refused drop leaves the other host's token alone")
    }

    // MARK: Session lifetime

    @Test("A list's late read just after the bar's drag ends takes the items once, and nothing after the grace")
    func asyncProviderArrivingRightAfterDragEndConsumesOnceAndRejectsReplay() async throws {
        let clock = StepClock()
        let sessions = LayoutDragSessionRegistry(now: { clock.instant })
        let items = ["Alpha", "Beta"].map(World.item)
        let bar = try Bar(items, sessions: sessions)
        bar.select(items)

        let payload = try bar.startDrag(from: items[0])
        bar.endDrag()
        clock.advance(.milliseconds(1900))
        #expect(await Self.listDrop(payload, into: bar.selection, sessions: sessions) == items.map(\.uniqueIdentifier))
        #expect(await Self.listDrop(payload, into: bar.selection, sessions: sessions) == nil, "a replay moves nothing")

        let late = try bar.startDrag(from: items[0])
        bar.endDrag()
        clock.advance(LayoutDragSessionRegistry.endGrace)
        #expect(await Self.listDrop(late, into: bar.selection, sessions: sessions) == nil, "the drag ended longer ago than the grace")

        // A new drag from the bar ends the one before it.
        let first = try bar.startDrag(from: items[0])
        let second = try bar.startDrag(from: items[0])
        clock.advance(LayoutDragSessionRegistry.endGrace)
        #expect(sessions.peek(first, into: bar.selection, source: .unseen) == nil)
        #expect(sessions.peek(second, into: bar.selection, source: .unseen) != nil)
    }

    @Test("A bar's token goes with its bar, even for the list, which can't see a drag's source")
    func freedBarsTokenGoes() throws {
        let sessions = LayoutDragSessionRegistry()
        let selection = Self.selection(["A"])
        var bar: NSObject? = NSObject()
        let barToken = try #require(bar.flatMap { sessions.begin(["A"], from: selection, bar: $0) })
        let listToken = try #require(sessions.begin(["A"], from: selection))
        #expect(sessions.peek(barToken, into: selection, source: .unseen) == ["A"])

        bar = nil
        #expect(sessions.peek(barToken, into: selection, source: .unseen) == nil, "its bar is gone")
        #expect(sessions.peek(listToken, into: selection, source: .unseen) == ["A"], "the list's token has no bar to lose")
    }

    @Test("Drags no drop took go after their lifetime, past the size bound, and when their selection goes")
    func cancelledProviderSessionsRespectTTLAndSizeBound() throws {
        let clock = StepClock()
        let sessions = LayoutDragSessionRegistry(now: { clock.instant })
        let selection = Self.selection(["A", "B"])
        func live(_ payload: Data) -> Bool {
            sessions.peek(payload, into: selection, source: .unseen) == ["A"]
        }

        let payloads = try (0 ... LayoutDragSessionRegistry.capacity).map { _ in try #require(sessions.begin(["A"], from: selection)) }
        #expect(!live(payloads[0]), "the oldest made room")
        #expect(payloads.dropFirst().allSatisfy(live))

        clock.advance(LayoutDragSessionRegistry.lifetime - .milliseconds(1))
        #expect(live(payloads[1]), "still inside its lifetime")
        clock.advance(.milliseconds(1))
        #expect(!payloads.contains(where: live))

        // A drag whose selection model went no longer holds a place: a full set takes a new drag without dropping one.
        let kept = try (1 ..< LayoutDragSessionRegistry.capacity).map { _ in try #require(sessions.begin(["A"], from: selection)) }
        var gone: LayoutSelectionModel? = Self.selection(["A"])
        let orphan = gone.flatMap { sessions.begin(["A"], from: $0) }
        #expect(orphan != nil)
        gone = nil
        let newest = try #require(sessions.begin(["A"], from: selection))
        #expect(kept.allSatisfy(live))
        #expect(live(newest))

        #expect(sessions.begin([], from: selection) == nil)
        #expect(sessions.begin(["A", "A"], from: selection) == nil)
        #expect(sessions.begin(["Z"], from: selection) == nil, "an item the bars don't show")
    }

    // MARK: A held saved layout (#474)

    @Test("Held, a bar refuses a selection drag as it enters and at its drop, before the token: nothing moves and the token goes unused")
    func heldLayoutRefusesBarDragsBeforeTheToken() async throws {
        let sessions = LayoutDragSessionRegistry()
        let items = ["Alpha", "Beta"].map(World.item)
        let ids = items.map(\.uniqueIdentifier)
        let bar = try Bar(items, sessions: sessions)
        bar.select(items)
        let payload = try bar.startDrag(from: items[0])
        let pasteboard = Self.pasteboard(payload)
        defer { pasteboard.releaseGlobally() }
        let drop = StubDrag(source: bar.scrollView, pasteboard: pasteboard)
        // Taken over the bar before the hold, so only the drop's own check stands between it and the token.
        try #require(bar.scrollView.draggingEntered(drop) == .move)
        // The record in use while held puts the items where they are, so the bar would plan the drag but for the hold.
        bar.world.appState.itemManager.defaultsStore.set(["visible": ids], forKey: SavedSectionOrderDefaults.key)
        HeldLayoutWorld.hold(bar.world.appState)
        guard case .success? = bar.container.dragPlan(for: ids) else {
            Issue.record("The held record doesn't plan the drag, so it can't show the hold refuses it")
            return
        }

        #expect(!bar.scrollView.performDragOperation(drop))
        #expect(bar.world.appState.layoutFeedback.refusal?.title == HeldLayoutText.layoutRefusal.title)
        bar.world.appState.layoutFeedback.clear()
        #expect(bar.scrollView.draggingEntered(drop) == [])
        #expect(bar.scrollView.draggingUpdated(drop) == [])
        #expect(bar.container.groupDropMarkerX == nil, "no drop marker")
        #expect(bar.world.appState.layoutFeedback.refusal?.title == HeldLayoutText.layoutRefusal.title)
        await bar.settle()
        #expect(bar.commands.isEmpty, "the mover never ran")
        #expect(sessions.peek(payload, into: bar.selection, source: .seen(bar.scrollView)) == ids, "the token is unused")
    }

    @Test("Held, the list refuses a drop after the mouse-up and before it takes the token: nothing moves and the token goes unused")
    func heldLayoutRefusesListDropBeforeTheToken() async throws {
        let sessions = LayoutDragSessionRegistry()
        let items = ["Alpha", "Beta"].map(World.item)
        let bar = try Bar(items, sessions: sessions)
        bar.select(items)
        let payload = try bar.startDrag(from: items[0])
        HeldLayoutWorld.hold(bar.world.appState)
        var dropped = [[String]]()

        await LayoutItemListDrop.finish(
            payload, selection: bar.selection, acceptedOn: Self.target, editableTarget: { Self.target },
            waitForMouseUp: { /* The mouse is already up. */ }, sessions: sessions, appState: bar.world.appState
        ) { ids in
            dropped.append(ids)
            await LayoutItemListDrop.move(ids, to: .init(section: .visible), selection: bar.selection, appState: bar.world.appState, onMoved: { _ in })
        }
        await bar.settle()
        #expect(dropped.isEmpty)
        #expect(bar.commands.isEmpty, "the mover never ran")
        #expect(bar.world.appState.layoutFeedback.refusal?.title == HeldLayoutText.layoutRefusal.title)
        #expect(sessions.peek(payload, into: bar.selection, source: .unseen) == items.map(\.uniqueIdentifier), "the token is unused")
    }

    @Test("Held, a drop on a folder's row is refused before the token is taken, and one on a plain group's row still lands")
    func heldLayoutRefusesFolderDropBeforeTheToken() throws {
        let sessions = LayoutDragSessionRegistry()
        let items = ["Alpha", "Beta", "Gamma", "Delta", "Epsilon"].map(World.item)
        // The folders' pictures go to a scratch folder of the test's own.
        let icons = FileManager.default.temporaryDirectory.appending(path: "HeldFolderDrop-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: icons, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: icons) }
        let bar = try GroupFolderIcons.$directoryForTesting.withValue(icons) { try Bar(items, sessions: sessions) }
        let appState = bar.world.appState
        appState.groupFolders.performSetup(with: appState)
        appState.groupFolders.refreshCache = { _ in /* No cache pass in a test. */ }
        let folder = try #require(appState.itemGroupManager.createGroup(name: "Folder", items: [items[0], items[1]]))
        appState.groupFolders.markFolder(folder.id, true)
        let plain = try #require(appState.itemGroupManager.createGroup(name: "Plain", items: [items[2], items[3]]))
        HeldLayoutWorld.hold(appState)
        let navigation = LayoutGroupNavigation(selection: bar.selection, appState: appState)
        bar.select([items[4]])
        let payload = try bar.startDrag(from: items[4])
        let pasteboard = Self.pasteboard(payload)
        defer { pasteboard.releaseGlobally() }
        var dropped = [[String]]()
        func drop(on group: MenuBarItemGroup) -> Bool {
            let view = LayoutGroupDropTarget.DropView()
            view.selection = bar.selection
            view.dragSessions = sessions
            view.refusesDrop = { navigation.refusesDropWhileLayoutHeld(on: group) }
            view.perform = { dropped.append($0) }
            return view.performDragOperation(StubDrag(source: bar.scrollView, pasteboard: pasteboard))
        }

        #expect(!drop(on: folder))
        #expect(dropped.isEmpty)
        #expect(appState.layoutFeedback.refusal?.title == HeldLayoutText.folderRefusal.title)
        #expect(sessions.peek(payload, into: bar.selection, source: .seen(bar.scrollView)) != nil, "the token is unused")
        #expect(!drop(on: plain), "a group's drop is never a move")
        #expect(dropped == [[items[4].uniqueIdentifier]], "a plain group's drop moves no item, so it takes the token and lands")
    }
}
