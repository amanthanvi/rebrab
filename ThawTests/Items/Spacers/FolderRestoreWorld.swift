//
//  FolderRestoreWorld.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// An app state with a real section controller over a scratch record, its folders set up, and items the test lists as
/// running (#291). The record is what the assertions read. Nothing reaches the menu bar: the hider only records plans,
/// and the cache pass after a folder's moves is counted instead of run.
@MainActor
final class FolderRestoreWorld {
    /// The controller's view of the app: the running items are the item cache's, and moves out of a locked section
    /// are the app's reveal gate's to allow, as in the app.
    @MainActor
    final class Context: SectionControlContext {
        weak var appState: AppState?

        var liveItems: [MenuBarItem] {
            appState?.itemManager.managedItems ?? []
        }

        var savedSectionOrder: [String: [String]] {
            [:]
        }

        var tempShowInterval: TimeInterval {
            1
        }

        var lockedSections: Set<MenuBarSectionName> {
            appState?.menuBarManager.revealGate.lockedSections ?? []
        }

        /// Set to refuse every move at the controller's commit while the gate itself still allows it: a refusal the
        /// folder transaction's own checks can't see coming.
        var refusesMoves = false
        /// Sections a move into is refused at the commit, the same way.
        var refusesMovesTo: Set<MenuBarSectionName> = []
        /// Record keys whose move is refused at the commit, the same way.
        var refusesKeys: Set<String> = []
        /// How many times the controller asked whether a move may run.
        private(set) var moveChecks = 0

        func allowsMove(_ keys: [String], to section: MenuBarSectionName) -> Bool {
            moveChecks += 1
            guard !refusesMoves, !refusesMovesTo.contains(section),
                  !keys.contains(where: { refusesKeys.contains(SectionLayoutRecord.key($0)) })
            else { return false }
            return appState?.menuBarManager.revealGate.allowsMove(keys, to: section) ?? true
        }

        func isMenuOpen(forItem _: String) async -> Bool {
            false
        }

        func hidingDidChange() { /* Nothing follows here. */ }
        func revealWillStart(alreadyRevealed _: Bool) { /* Nothing follows here. */ }
        func restoreOrder(revealing _: MenuBarSectionName) async { /* Nothing follows here. */ }
        func orderDidCommit() { /* Nothing follows here. */ }
    }

    private let suites = ScratchSuites(prefix: "FolderRestoreWorld")
    let world = LayoutEditorWorld()
    let context = Context()
    let hider = RevealRoomWiringTests.Hider()
    let controller: RebrabSectionController
    /// How many cache passes the folders asked for.
    private(set) var refreshes = 0
    let undoManager: UndoManager
    let script = RevealLockScript()
    let clock = RevealLockClock()

    var appState: AppState {
        world.appState
    }

    var folders: GroupFolders {
        appState.groupFolders
    }

    var groups: MenuBarItemGroupManager {
        appState.itemGroupManager
    }

    init() throws {
        controller = try RebrabSectionController(context: context, hider: hider, defaults: #require(suites.make()), ownBundleIDs: [])
        context.appState = world.appState
        world.appState.menuBarManager.sectionController = controller
        // The item manager reaches the folders through its app state, which its full setup would attach.
        world.appState.itemManager.appState = world.appState
        undoManager = world.appState.layoutUndo
        undoManager.groupsByEvent = false
        setUp(world.appState.groupFolders)
    }

    /// Sets up folders as the app does, with the cache pass counted.
    func setUp(_ folders: GroupFolders) {
        folders.performSetup(with: appState)
        folders.refreshCache = { [weak self] _ in self?.refreshes += 1 }
    }

    /// An item of app com.example.<app>.
    static func item(_ app: String, _ title: String) -> MenuBarItem {
        LayoutEditorWorld.item(MenuBarItemTag(namespace: .string("com.example.\(app)"), title: title, instanceIndex: 0))
    }

    /// Lists exactly these items as running; anything else has quit.
    func run(_ items: [MenuBarItem]) {
        world.seat(items)
    }

    /// Writes the record directly, as another edit would.
    func place(_ section: MenuBarSectionName, _ items: MenuBarItem...) {
        for item in items {
            controller.setSection(section, identifier: item.uniqueIdentifier)
        }
    }

    func section(_ item: MenuBarItem) -> MenuBarSectionName? {
        controller.sectionAssignment[item.canonicalIdentifier]
    }

    func group(_ items: [MenuBarItem]) throws -> UUID {
        try #require(groups.createGroup(name: nil, items: items)).id
    }

    /// items, from before, made a folder: in Hidden now.
    func folder(_ items: [MenuBarItem], before: MenuBarSectionName = .visible) throws -> UUID {
        for item in items {
            place(before, item)
        }
        let id = try group(items)
        folder(id, true)
        for item in items {
            try #require(section(item) == .hidden)
        }
        return id
    }

    /// Layout's Add to, as the selection, the item menu, the item editor and the Groups tab's drop run it.
    func add(_ items: [MenuBarItem], to target: UUID, in section: [MenuBarItem]) throws {
        let grouping = LayoutSelectionGrouping(items: items, sectionItems: section, manager: groups, undoManager: undoManager, folders: folders, screen: .open)
        let resolved = try #require(grouping.joinableGroups.first { $0.origin == .user(target) })
        grouping.add(to: resolved)
    }

    /// Adds item to folder id and takes its app's items along, as Layout's Add to Group does, in one undo step.
    func join(_ item: MenuBarItem, to id: UUID) {
        folders.join([item], into: id, manager: groups, actionName: "Add to Folder", undoManager: undoManager) { _ in /* Read from the record. */ }
    }

    func notes(_ id: UUID) -> FolderPriorSections.Entry? {
        folders.priorSectionsEntry(for: id)
    }

    func isFolder(_ id: UUID) -> Bool {
        folders.isFolder(.user(id))
    }

    /// The Groups tab's switch, which passes no members of its own here.
    func folder(_ id: UUID, _ isFolder: Bool, folders: GroupFolders? = nil) {
        (folders ?? self.folders).setFolder(isFolder, for: .user(id), members: [])
    }

    /// Layout's and the item editor's Show as a Folder, in one undo group.
    func setFolder(_ isFolder: Bool, for origin: MenuBarItemGroupOrigin, members: [MenuBarItem], name: String) {
        undoManager.beginUndoGrouping()
        LayoutEditUndo.setFolder(
            isFolder, for: origin, members: members, name: name,
            manager: groups, folders: folders, undoManager: undoManager
        )
        undoManager.endUndoGrouping()
    }

    /// Imports a small PNG into icons as a folder's picture, and returns its name.
    static func importPicture(into icons: URL) throws -> String {
        let source = icons.appending(path: "source.png")
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        try #require(rep.representation(using: .png, properties: [:])).write(to: source)
        return try GroupFolderIcons.importImage(from: source, into: icons)
    }

    /// Locks sections behind a scripted Touch ID, from here on.
    func lock(_ sections: [MenuBarSectionName] = [.hidden], answering outcomes: [RevealGate.Outcome]) throws {
        let gate = try RevealLockFixture.gate(script, clock, RevealLockFixture.defaults(), locking: sections)
        script.outcomes = outcomes
        appState.menuBarManager.revealGate = gate
        gate.attach(appState.menuBarManager)
    }

    /// Runs body (an undo, a redo, a keyboard move) and waits for the Layout tasks it started (LayoutSectionMoveUndo.task),
    /// whose moves leave the main actor, so no fixed number of yields is sure to reach their end.
    func awaitingLayoutTasks(_ body: () -> Void) async {
        let record = LayoutSectionMoveUndo.TaskRecord()
        LayoutSectionMoveUndo.$tasksForTesting.withValue(record) { body() }
        for task in record.tasks {
            await task.value
        }
    }

    /// Lets an asked authorization run and what follows it.
    func settle(until condition: () -> Bool = { false }) async {
        await RevealLockFixture.yield(until: condition)
        await RevealLockFixture.yield { false }
    }

    /// Waits for the group observation's reconcile to make id a folder or not.
    func waitForFolder(_ id: UUID, _ isFolder: Bool) async {
        await waitUntil {
            self.isFolder(id) == isFolder
        } tracking: {
            _ = self.isFolder(id)
        }
    }

    /// Holds the first wave until opened; later waves pass at once.
    @MainActor
    final class WaveGate {
        private(set) var calls = 0
        private var waiting: CheckedContinuation<Void, Never>?
        private var isOpen = false

        func run() async -> MenuBarItemSpacingManager.ApplyOutcome {
            calls += 1
            if calls == 1, !isOpen {
                await withCheckedContinuation { waiting = $0 }
            }
            return .init(didRelaunch: false, recoveredBundleIDs: [], failedAppNames: [])
        }

        func open() {
            isOpen = true
            waiting?.resume()
            waiting = nil
        }
    }
}
