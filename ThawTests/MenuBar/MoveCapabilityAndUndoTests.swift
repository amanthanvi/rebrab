//
//  MoveCapabilityAndUndoTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056, wringer 01#10: an authorized move runs under a capability for exactly that move, its keys, the locked
/// sections they leave and the sections they go to, which opens nothing else and ends with the move, at a hard relock,
/// at a new lock and at its deadline. Undo and redo out of a locked section ask first, and register their inverse at
/// once, filled only with what landed (#353).
@MainActor
@Suite("Move capability and undo", .serialized, .scratchDefaults, .timeLimit(.minutes(10)))
struct MoveCapabilityAndUndoTests {
    private let script = RevealLockScript()
    private let clock = RevealLockClock()
    private let defaults: UserDefaults

    init() throws {
        defaults = try RevealLockFixture.defaults()
    }

    private func gate(locking sections: [MenuBarSectionName]) -> RevealGate {
        RevealLockFixture.gate(script, clock, defaults, locking: sections)
    }

    // MARK: The capability

    @Test("A capability covers exactly its keys, each to its own section, from the locked sections it was asked about")
    func capabilityAuthorizesExactKeysAndDestinationOnly() async {
        RevealLockFixture.assign(["com.a:A": .alwaysHidden, "com.a:A2": .alwaysHidden, "com.b:B": .alwaysHidden], in: defaults)
        let gate = gate(locking: [.hidden, .alwaysHidden])
        var inside: [Bool] = []
        let ran = await gate.withMoveAuthorization(moving: ["com.a:A": .visible]) {
            inside.append(gate.allowsMove(["com.a:A"], to: .visible))
            inside.append(gate.allowsMove(["com.a:A2"], to: .visible))
            inside.append(gate.allowsMove(["com.b:B"], to: .visible))
            inside.append(gate.allowsMove(["com.a:A"], to: .hidden))
            // Another edit puts it behind the other lock while this one runs: a source it wasn't asked about.
            RevealLockFixture.assign(["com.a:A": .hidden, "com.b:B": .alwaysHidden], in: defaults)
            inside.append(gate.allowsMove(["com.a:A"], to: .visible))
            return true
        }
        #expect(ran == true)
        #expect(script.asked == 1)
        #expect(inside == [true, false, false, false, false], "its key to its section; not another key, its app's or not, section or source")
    }

    @Test("A child task inherits only the move it was started in, while that move runs; a detached task inherits nothing")
    func inheritedChildTaskCannotMoveOtherItemOrDifferentDestinationOrNewStrandedKey() async {
        RevealLockFixture.assign(["com.a:A": .alwaysHidden, "com.b:B": .alwaysHidden], in: defaults)
        let gate = gate(locking: [.alwaysHidden])
        var child: [Bool] = []
        var detached: Bool?
        var late: Task<Bool, Never>?
        let (after, ended) = AsyncStream.makeStream(of: Void.self)
        _ = await gate.withMoveAuthorization(moving: ["com.a:A": .visible]) {
            child = await Task { @MainActor in
                [
                    gate.allowsMove(["com.a:A"], to: .visible),
                    gate.allowsMove(["com.b:B"], to: .visible),
                    gate.allowsMove(["com.a:A"], to: .hidden),
                    gate.allowsMove(["com.a:A", "com.b:B"], to: .visible),
                ]
            }.value
            detached = await Task.detached { @MainActor in gate.allowsMove(["com.a:A"], to: .visible) }.value
            late = Task { @MainActor in
                for await _ in after { break }
                return gate.allowsMove(["com.a:A"], to: .visible)
            }
        }
        ended.yield()
        ended.finish()
        #expect(child == [true, false, false, false], "a key it didn't ask about, alone or alongside, is refused")
        #expect(detached == false)
        #expect(await late?.value == false, "a task the move started holds nothing once the move has returned")
    }

    @Test("An automatic task started inside a move holds none of its capability; an explicit edit's task keeps it")
    func automaticTaskStripsActiveMoveCapability() async {
        RevealLockFixture.assign(["com.a:A": .alwaysHidden], in: defaults)
        let gate = gate(locking: [.alwaysHidden])
        var explicit: Bool?
        var automatic: (id: UUID?, allowed: Bool)?
        _ = await gate.withMoveAuthorization(moving: ["com.a:A": .visible]) {
            await ExplicitLayoutEdit.task { explicit = gate.allowsMove(["com.a:A"], to: .visible) }.value
            await ExplicitLayoutEdit.automaticTask {
                automatic = (MoveCapabilityScope.activeID, gate.allowsMove(["com.a:A"], to: .visible))
            }.value
        }
        #expect(explicit == true)
        #expect(automatic != nil)
        #expect(automatic?.id == nil)
        #expect(automatic?.allowed == false)
    }

    @Test("A task inside a move holds its capability only until it's cancelled")
    func cancelledTaskHoldsNoCapability() async {
        RevealLockFixture.assign(["com.a:A": .alwaysHidden], in: defaults)
        let gate = gate(locking: [.alwaysHidden])
        var allowed: [Bool] = []
        _ = await gate.withMoveAuthorization(moving: ["com.a:A": .visible]) {
            allowed = await Task { @MainActor in
                let before = gate.allowsMove(["com.a:A"], to: .visible)
                withUnsafeCurrentTask { $0?.cancel() }
                return [before, gate.allowsMove(["com.a:A"], to: .visible)]
            }.value
        }
        #expect(allowed == [true, false])
    }

    @Test("A capability is read against its deadline with no timer, and ends at a hard relock or a new lock or epoch, not a rehide")
    func capabilityExpiresByDeadlineWithoutTimerAndOnHardRelock() async {
        RevealLockFixture.assign(["com.a:A": .alwaysHidden], in: defaults)
        let gate = gate(locking: [.alwaysHidden])
        var reads: [Bool] = []
        _ = await gate.withMoveAuthorization(moving: ["com.a:A": .visible]) {
            reads.append(gate.allowsMove(["com.a:A"], to: .visible))
            gate.relock()
            reads.append(gate.allowsMove(["com.a:A"], to: .visible))
            clock.advance(RevealGate.longestUnlock)
            reads.append(gate.allowsMove(["com.a:A"], to: .visible))
        }
        #expect(reads == [true, true, false], "a benign rehide leaves it; its deadline, read, ends it")

        var hard: [Bool] = []
        _ = await gate.withMoveAuthorization(moving: ["com.a:A": .visible]) {
            hard.append(gate.allowsMove(["com.a:A"], to: .visible))
            gate.relockAndHide()
            hard.append(gate.allowsMove(["com.a:A"], to: .visible))
        }
        #expect(hard == [true, false])

        var newLock: [Bool] = []
        _ = await gate.withMoveAuthorization(moving: ["com.a:A": .visible]) {
            newLock.append(gate.allowsMove(["com.a:A"], to: .visible))
            gate.setLock(true, .hidden)
            newLock.append(gate.allowsMove(["com.a:A"], to: .visible))
        }
        #expect(newLock == [true, false])

        // A lock turned on where nothing relocks here (another window of the app, say): the epoch alone ends it.
        var newEpoch: [Bool] = []
        _ = await gate.withMoveAuthorization(moving: ["com.a:A": .visible]) {
            newEpoch.append(gate.allowsMove(["com.a:A"], to: .visible))
            gate.settings.setLocks(true, .hidden)
            newEpoch.append(gate.allowsMove(["com.a:A"], to: .visible))
        }
        #expect(newEpoch == [true, false])
        #expect(script.asked == 4)
    }

    @Test("A capability opens nothing: the section stays locked and screened, and its item still needs its own grant")
    func capabilityNeverSatisfiesIsLockedIsScreenedNeedsItemGrantOrMayStillPress() async {
        RevealLockFixture.assign(["com.a:A": .alwaysHidden], in: defaults)
        let gate = gate(locking: [.alwaysHidden])
        var seen: [Bool] = []
        _ = await gate.withMoveAuthorization(moving: ["com.a:A": .visible]) {
            seen = [gate.isLocked(.alwaysHidden), gate.isScreened("com.a:A"), gate.needsItemGrant("com.a:A"), gate.isOpenedItem("com.a:A")]
        }
        #expect(seen == [true, true, true, false])
        #expect(gate.lockedSections == [.alwaysHidden])
    }

    @Test("A move inside a move it covers runs at once and asks nothing more")
    func nestedCoveredMoveAsksOnce() async {
        RevealLockFixture.assign(["com.a:A": .alwaysHidden], in: defaults)
        let gate = gate(locking: [.alwaysHidden])
        var nested = 0
        _ = await gate.withMoveAuthorization(moving: ["com.a:A": .visible]) {
            gate.authorizingMove(moving: ["com.a:A": .visible]) { nested += 1 }
        }
        #expect(nested == 1, "it ran inside, at once")
        #expect(script.asked == 1)
    }

    @Test("A cache pass a move awaits never carries its capability: it's stripped before the pass's own work")
    func cachePassStripsTheCapability() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appending(path: "Thaw/Items/Manager/MenuBarItemManager+Cache.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "func cacheItemsRegardless("))
        let end = try #require(source.range(of: "private func cacheItemsOutsideLayoutEdit("))
        let body = source[start.upperBound ..< end.lowerBound]
        let strip = try #require(body.range(of: "MoveCapabilityScope.$activeID.withValue(nil)"))
        let pass = try #require(body.range(of: "await cacheItemsOutsideLayoutEdit("))
        #expect(strip.lowerBound < pass.lowerBound)
    }

    // MARK: Stranded keys

    @Test("A move that strands a key in a locked section asks, though its own items are unlocked, and covers that key")
    func strandedKeyInAnotherLockedSectionIsPromptedAndCovered() async throws {
        let world = try FolderRestoreWorld()
        let shown = FolderRestoreWorld.item("Bravo", "D"), listed = FolderRestoreWorld.item("Bravo", "Item-1")
        world.run([shown, listed])
        world.place(.hidden, shown, listed)
        world.controller.setSection(.alwaysHidden, identifier: "com.example.Bravo:Gone")
        try world.lock([.alwaysHidden], answering: [.granted])
        var refusal: MenuBarGroupMoveRefusal??
        await TableListedIDs.$scoped.withValue(TableListedIDs()) {
            MenuBarItemAXProvider.tableListedWindowIDs.withLock { $0 = ([listed.windowID: listed.bounds], []) }
            #expect(world.controller.assignGroup([shown, listed], to: .visible, atomically: true) == .lockedSection, "unasked, it's refused")
            refusal = await world.appState.menuBarManager.revealGate.withMoveAuthorization(moving: [
                shown.uniqueIdentifier: .visible, listed.uniqueIdentifier: .visible,
            ], carriesAbsentSiblings: false) {
                world.controller.assignGroup([shown, listed], to: .visible, atomically: true)
            }
        }
        #expect(world.script.asked == 1, "the stranded key's lock asked")
        #expect(refusal == .some(nil), "and the move landed under it")
        #expect(world.controller.authoredSection(for: "com.example.Bravo:Gone") == .visible)
    }

    // MARK: Undo

    /// An item moved from Visible into Hidden, as one batch step (`registerMoves`, which shows no HUD), with Hidden then
    /// locked: its undo takes it back out of a locked section.
    private func batchMovedIntoLockedHidden(_ world: FolderRestoreWorld, answering: [RevealGate.Outcome]) throws -> MenuBarItem {
        let item = FolderRestoreWorld.item("Kilo", "K")
        world.run([item])
        world.place(.hidden, item)
        try world.lock([.hidden], answering: answering)
        world.undoManager.beginUndoGrouping()
        LayoutSectionMoveUndo.registerMoves(back: [.visible: [item.tag]], forward: [.hidden: [item.tag]], appState: world.appState)
        world.undoManager.endUndoGrouping()
        return item
    }

    @Test("Undo out of a locked section asks, lands, and leaves Redo in place; Redo lands and leaves Undo")
    func singleItemUndoAndRedoPreserveCanRedoViaDeferredInverse() async throws {
        let world = try FolderRestoreWorld()
        let item = try batchMovedIntoLockedHidden(world, answering: [.granted])

        world.undoManager.undo()
        #expect(world.undoManager.canRedo, "its inverse is registered at once")
        await world.settle { world.section(item) == .visible }
        #expect(world.section(item) == .visible)
        #expect(world.script.asked == 1)
        #expect(world.undoManager.canRedo)
        #expect(!world.undoManager.canUndo, "landing added no step")
        #expect(world.appState.menuBarManager.revealGate.isLocked(.hidden), "and opened nothing")

        world.undoManager.redo()
        await world.settle { world.section(item) == .hidden }
        #expect(world.section(item) == .hidden)
        #expect(world.undoManager.canUndo)
    }

    @Test("A Redo pressed while the Undo waits for its answer does nothing and asks nothing; the Undo then lands")
    func earlySecondUndoWhilePendingIsSafeNoOp() async throws {
        let world = try FolderRestoreWorld()
        let item = try batchMovedIntoLockedHidden(world, answering: [])
        world.script.holdsDialog = true
        world.undoManager.undo()
        await world.settle { world.script.asked == 1 }
        #expect(world.undoManager.canRedo)
        world.undoManager.redo()
        await world.settle()
        #expect(world.section(item) == .hidden, "the pending inverse has nothing to run yet")
        #expect(world.script.asked == 1)
        world.script.release(.granted)
        await world.settle { world.section(item) == .visible }
        #expect(world.section(item) == .visible)
        #expect(world.script.asked == 1)
    }

    @Test("A batch Undo cancelled at its answer moves nothing and leaves no Redo or step")
    func dismissedBatchUndoLeavesNoRedo() async throws {
        let world = try FolderRestoreWorld()
        let item = try batchMovedIntoLockedHidden(world, answering: [.dismissed])
        world.undoManager.undo()
        #expect(world.undoManager.canRedo, "its inverse is registered at once")
        await world.settle { world.script.asked == 1 }
        await world.settle()
        #expect(world.section(item) == .hidden)
        #expect(!world.undoManager.canRedo)
        #expect(!world.undoManager.canUndo)
    }

    @Test("A multi-selection Undo that moves nothing, cancelled or refused at the commit, leaves no Redo")
    func multiSelectionUndoThatMovesNothingLeavesNoRedo() async throws {
        let world = try FolderRestoreWorld()
        let item = FolderRestoreWorld.item("Oscar", "O")
        // In Hidden's list too, so the step's plan is a move out of Hidden, not a reorder.
        world.world.seat([item], in: .hidden)
        world.place(.hidden, item)
        try world.lock([.hidden], answering: [.dismissed, .granted])
        let forward = LayoutBatchMove(itemIDs: [item.uniqueIdentifier], section: .hidden, placement: .end)
        let restoring = [LayoutBatchMove(itemIDs: [item.uniqueIdentifier], section: .visible, placement: .start)]
        func undo(asked: Int) async {
            world.undoManager.beginUndoGrouping()
            LayoutBatchMoveUndo.register(forward: forward, restoring: restoring, appState: world.appState)
            world.undoManager.endUndoGrouping()
            await world.awaitingLayoutTasks {
                world.undoManager.undo()
                #expect(world.undoManager.canRedo, "its inverse is registered at once")
            }
            #expect(world.script.asked == asked)
        }
        await undo(asked: 1)
        #expect(world.section(item) == .hidden)
        #expect(!world.undoManager.canRedo, "cancelled, its inverse is taken back")

        // Answered, then refused at the commit: the step ran and moved nothing.
        world.appState.layoutFeedback.clear()
        world.context.refusesMoves = true
        await undo(asked: 2)
        #expect(world.appState.layoutFeedback.refusal != nil, "the step ran its moves")
        #expect(world.section(item) == .hidden)
        #expect(!world.undoManager.canRedo, "a step that moved nothing takes it back too")
    }

    @Test("A single item's Undo registers its Redo at once; dismissed, it moves nothing and leaves no Redo or step")
    func dismissedUndoLeavesNoRedo() async throws {
        let world = try FolderRestoreWorld()
        let item = FolderRestoreWorld.item("Kilo", "K")
        world.run([item])
        world.place(.visible, item)
        try world.lock([.hidden], answering: [.dismissed])
        world.undoManager.beginUndoGrouping()
        #expect(LayoutSectionMoveUndo.setSection(.hidden, of: item, from: .visible, controller: world.controller, appState: world.appState, undoManager: world.undoManager))
        world.undoManager.endUndoGrouping()
        #expect(world.undoManager.undoActionName == String(localized: "Move Item"), "a lock is on: the step names no item")
        #expect(LayoutSectionMoveUndo.actionName(moving: item, appState: AppState()) == String(localized: "Move \(item.displayName)"))

        world.undoManager.undo()
        #expect(world.undoManager.canRedo, "its inverse is registered at once, while undoing")
        await world.settle { world.script.asked == 1 }
        await world.settle()
        #expect(world.section(item) == .hidden)
        #expect(!world.undoManager.canRedo)
        #expect(!world.undoManager.canUndo)
    }

    @Test("An undo of moves into two sections whose second is refused fills its redo with the first's items only")
    func twoTargetBatchPartialRefusalFillsInverseOnlyForCommittedSubset() async throws {
        let world = try FolderRestoreWorld()
        let one = FolderRestoreWorld.item("Lima", "L"), two = FolderRestoreWorld.item("Mike", "M")
        world.run([one, two])
        world.place(.hidden, one, two)
        // Hidden is locked, so the undo asks, and its inverse waits for what lands.
        try world.lock([.hidden], answering: [.granted, .granted])
        world.undoManager.beginUndoGrouping()
        LayoutSectionMoveUndo.registerMoves(back: [.visible: [one.tag], .alwaysHidden: [two.tag]], forward: [.hidden: [one.tag, two.tag]], appState: world.appState)
        world.undoManager.endUndoGrouping()
        // Two's way back to Always Hidden is refused at the commit, one's to Visible isn't.
        world.context.refusesMovesTo = [.alwaysHidden]
        await world.awaitingLayoutTasks { world.undoManager.undo() }
        #expect(world.section(one) == .visible)
        #expect(world.section(two) == .hidden)
        world.context.refusesMovesTo = []
        await world.awaitingLayoutTasks { world.undoManager.redo() }
        #expect(world.section(one) == .hidden, "the redo takes back what landed")
        #expect(world.section(two) == .hidden, "and moves nothing that didn't")
        #expect(world.undoManager.undoActionName == LayoutBatchMoveUndo.actionName(count: 1))
        // Undone again, with nothing refusing Always Hidden now: a whole inverse would take two there.
        await world.awaitingLayoutTasks { world.undoManager.undo() }
        #expect(world.section(one) == .visible)
        #expect(world.section(two) == .hidden, "it never moved, so it isn't moved back")
        #expect(world.script.asked == 2)
    }

    // MARK: Arrival and move-item

    @Test("move-item's live environment asks before it moves an item out of a locked section")
    func liveMoveItemAsksFirst() async throws {
        let world = try FolderRestoreWorld()
        let item = FolderRestoreWorld.item("Sierra", "S")
        world.run([item])
        world.place(.hidden, item)
        try world.lock([.hidden], answering: [.dismissed])
        let environment = SettingsURIHandler.LauncherEnvironment(appState: world.appState)
        let outcome = await environment.moveItems(LayoutBatchMove(itemIDs: [item.uniqueIdentifier], section: .visible, placement: .end))
        #expect(world.script.asked == 1, "it asked, through LauncherEnvironment.authorizedMove")
        #expect(outcome == .refused(.moveRefused))
        #expect(world.section(item) == .hidden)
    }

    @Test("An arrival's assignment out of a locked section runs under its capability and writes no section grant")
    func arrivalTriageAndURIMoveUseCapabilityWithoutTouchingSectionGrants() async {
        RevealLockFixture.assign(["com.n:N": .hidden], in: defaults)
        let gate = gate(locking: [.hidden])
        var record: [String: MenuBarSectionName] = ["com.n:N": .hidden]
        var during: [Bool] = []
        let why = await ArrivalTriage.assign(
            ["com.n:N"], to: .visible, gate: gate,
            assignSection: { identifier in
                during.append(gate.allowsMove([identifier], to: .visible))
                during.append(gate.isLocked(.hidden))
                record[identifier] = .visible
            },
            authoredSection: { record[$0] ?? .visible }
        )
        #expect(why == nil)
        #expect(during == [true, true], "covered, with Hidden still locked")
        #expect(script.asked == 1)
        #expect(gate.isLocked(.hidden))
        #expect(!gate.allowsMove(["com.n:N"], to: .visible), "the capability ended with the assignment")
    }
}
