//
//  FolderTransactionRevealLockTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// MB-SEC-056, wringer 02#10: Folder on and Add to a folder are each one transaction, worked out before anything is
/// asked or written, authorized once, checked again under that authorization, and refused before their first write, so
/// a cancel or a refusal leaves no group edit, folder flag, notes, undo step or move behind.
@MainActor
@Suite("Folder transactions under the reveal lock", .serialized, .scratchDefaults, .timeLimit(.minutes(10)))
struct FolderTransactionRevealLockTests {
    private typealias World = FolderRestoreWorld

    private static let apple = World.item("Apple", "A1"), appleTwo = World.item("Apple", "A2")
    private static let bravo = World.item("Bravo", "B"), zulu = World.item("Zulu", "Z")

    init() {
        // A swap left by another suite would refuse every folder change here.
        SwapMemory.clear()
    }

    /// Folder F holds Apple's first item and Bravo, both from Visible, so both are in Hidden; group G holds Apple's
    /// second item and Zulu in Visible. G's Folder on takes Apple's first item out of F, which then puts Bravo back.
    private func twoGroups(_ world: World) throws -> (folder: UUID, group: UUID) {
        world.run([Self.apple, Self.bravo, Self.zulu])
        world.place(.visible, Self.apple, Self.bravo)
        let folder = try world.group([Self.apple, Self.bravo])
        world.folder(folder, true)
        world.run([Self.apple, Self.appleTwo, Self.bravo, Self.zulu])
        world.place(.visible, Self.appleTwo, Self.zulu)
        let group = try world.group([Self.appleTwo, Self.zulu])
        try #require(world.section(Self.apple) == .hidden && world.section(Self.bravo) == .hidden)
        return (folder, group)
    }

    private func revisions(_ world: World) -> [UInt64] {
        MenuBarSectionName.allCases.map { world.controller.sectionEditRevision(for: $0) }
    }

    /// Layout's Folder on, with its undo step.
    private func folderOn(_ world: World, _ id: UUID) {
        LayoutEditUndo.setFolder(true, for: .user(id), members: [], name: "Duo", manager: world.groups, folders: world.folders, undoManager: world.undoManager)
    }

    // MARK: Cancels

    @Test("Folder on cancelled at its one prompt leaves no group edit, folder, notes, undo step or move")
    func cancellingFolderOnFromLockedAlwaysHiddenLeavesNoGroupFolderNotesOrUndo() async throws {
        let world = try World()
        let deep = World.item("Delta", "D"), shown = World.item("Echo", "E"), sibling = World.item("Echo", "E2")
        world.run([deep, shown, sibling])
        world.place(.alwaysHidden, deep)
        world.place(.visible, shown, sibling)
        // Echo's other item isn't in the group: Folder on's edit would add it, so a cancel shows whether it ran.
        let id = try world.group([deep, shown])
        let groups = world.groups.snapshot(), before = revisions(world)
        try world.lock([.alwaysHidden], answering: [.dismissed])

        folderOn(world, id)
        await world.settle { world.script.asked == 1 }
        await world.settle()
        #expect(world.script.asked == 1)
        #expect(!world.isFolder(id))
        #expect(world.notes(id) == nil)
        #expect(world.groups.snapshot() == groups)
        #expect(world.section(deep) == .alwaysHidden && world.section(shown) == .visible && world.section(sibling) == .visible)
        #expect(revisions(world) == before)
        #expect(!world.undoManager.canUndo)
    }

    @Test("An automatic group's Folder on, cancelled, makes no user group of it")
    func cancellingAutomaticFolderOnMakesNoGroup() async throws {
        let world = try World()
        let one = World.item("Foxtrot", "F1"), two = World.item("Foxtrot", "F2")
        world.run([one, two])
        world.place(.alwaysHidden, one)
        world.place(.visible, two)
        let groups = world.groups.snapshot()
        try world.lock([.alwaysHidden], answering: [.dismissed])
        var declined = 0
        world.folders.setFolder(true, for: .automatic(one.tag.namespace), members: [one, two], declined: { declined += 1 })
        await world.settle { declined == 1 }
        #expect(declined == 1)
        #expect(world.groups.snapshot() == groups)
        #expect(world.section(one) == .alwaysHidden)
    }

    @Test("Add to a folder cancelled at its one prompt leaves membership, notes, undo and its apps' items as they were")
    func cancellingAddToFolderLeavesMembershipNotesAndUndoUnchanged() async throws {
        let world = try World()
        let xray = World.item("Xray", "X"), yankee = World.item("Yankee", "Y")
        let joining = World.item("Golf", "G1"), sibling = World.item("Golf", "G2")
        world.run([xray, yankee, joining, sibling])
        world.place(.visible, xray, yankee)
        let folder = try world.group([xray, yankee])
        world.folder(folder, true)
        world.place(.hidden, joining)
        world.place(.alwaysHidden, sibling)
        let groups = world.groups.snapshot(), notes = world.notes(folder), before = revisions(world)
        try world.lock([.alwaysHidden], answering: [.dismissed])

        var landed: Bool?
        let grouping = LayoutSelectionGrouping(items: [joining], sectionItems: [xray, yankee, joining], manager: world.groups, undoManager: world.undoManager, folders: world.folders, screen: .open)
        let target = try #require(grouping.joinableGroups.first { $0.origin == .user(folder) })
        grouping.add(to: target) { landed = $0 }
        await world.settle { landed != nil }
        #expect(landed == false)
        #expect(world.script.asked == 1)
        #expect(world.groups.snapshot() == groups)
        #expect(world.notes(folder) == notes)
        #expect(world.section(sibling) == .alwaysHidden)
        #expect(revisions(world) == before)
        #expect(!world.undoManager.canUndo)
    }

    @Test("Add to a folder under a lock asks once for the group edit and its apps' items together, as one undo step")
    func addToFolderUnderLockAsksOnce() async throws {
        let world = try World()
        let xray = World.item("Xray", "X"), yankee = World.item("Yankee", "Y")
        let joining = World.item("Golf", "G1"), sibling = World.item("Golf", "G2")
        world.run([xray, yankee, joining, sibling])
        world.place(.visible, xray, yankee)
        let folder = try world.group([xray, yankee])
        world.folder(folder, true)
        world.place(.hidden, joining)
        world.place(.alwaysHidden, sibling)
        try world.lock([.alwaysHidden], answering: [.granted])

        var landed: Bool?
        let grouping = LayoutSelectionGrouping(items: [joining], sectionItems: [xray, yankee, joining], manager: world.groups, undoManager: world.undoManager, folders: world.folders, screen: .open)
        let target = try #require(grouping.joinableGroups.first { $0.origin == .user(folder) })
        grouping.add(to: target) { landed = $0 }
        await world.settle { landed != nil }
        #expect(landed == true)
        #expect(world.script.asked == 1)
        #expect(world.groups.groupSet.group(id: folder)?.contains(sibling.uniqueIdentifier) == true)
        #expect(world.section(sibling) == .hidden)
        #expect(world.undoManager.undoActionName == String(localized: "Add to Group"), "a lock is on: the step names no group")
    }

    // MARK: Refusals before the first write

    @Test("A move refused after the checks carries nothing and takes back the group edit, the flag and the notes")
    func primaryMoveRefusalSkipsNativeCarryAndRestoresGroupSnapshot() throws {
        let world = try World()
        let shown = World.item("Hotel", "H1"), other = World.item("India", "I")
        world.run([shown, other])
        world.place(.visible, shown, other)
        // An item of Hotel's that isn't running, which Per-app would carry along with a move that landed.
        world.controller.setSection(.visible, identifier: "com.example.Hotel:Quit")
        let id = try world.group([shown, other])
        let groups = world.groups.snapshot()
        world.context.refusesMoves = true
        var declined = 0, completed = 0
        GroupFolders.$perAppForTesting.withValue(true) {
            world.folders.setFolder(true, for: .user(id), members: [], completion: { _, _, _ in completed += 1 }, declined: { declined += 1 })
        }
        #expect(declined == 1 && completed == 0)
        #expect(!world.isFolder(id))
        #expect(world.notes(id) == nil)
        #expect(world.groups.snapshot() == groups)
        #expect(world.section(shown) == .visible)
        #expect(world.controller.authoredSection(for: "com.example.Hotel:Quit") == .visible, "nothing was carried")
    }

    @Test("A Folder on whose commit skips one of its planned items is refused, and its group edit, flag and notes go back")
    func partlySkippedCommitIsTakenBack() throws {
        let world = try World()
        let shown = World.item("Uniform", "U"), other = World.item("Victor", "V")
        world.run([shown, other])
        world.place(.visible, shown, other)
        let id = try world.group([shown, other])
        let groups = world.groups.snapshot()
        // The commit keeps Victor where it is, as the lock keeps a key the checks before it didn't see (a stranded key the
        // restore's record changed under them); the move of several lands the rest.
        world.context.refusesKeys = [other.canonicalIdentifier]
        var declined = 0, completed = 0
        world.folders.setFolder(true, for: .user(id), members: [], completion: { _, _, _ in completed += 1 }, declined: { declined += 1 })
        #expect(declined == 1 && completed == 0, "a split app never reports success")
        #expect(!world.isFolder(id))
        #expect(world.notes(id) == nil)
        #expect(world.groups.snapshot() == groups)
        #expect(world.section(other) == .visible)
        #expect(world.section(shown) == .hidden, "what did move stays where it went")
    }

    @Test("A section change's commit that didn't land carries no absent item of its app; one that landed does")
    func carryFollowsOnlyALandedCommit() throws {
        let world = try World()
        let shown = World.item("Juliett", "J1")
        world.run([shown])
        world.place(.visible, shown)
        world.controller.setSection(.visible, identifier: "com.example.Juliett:Quit")
        let manager = world.appState.itemManager
        #expect(!manager.commitKeepingAppsTogether([shown], to: .hidden, carrying: true) { false })
        #expect(world.controller.authoredSection(for: "com.example.Juliett:Quit") == .visible)
        #expect(manager.commitKeepingAppsTogether([shown], to: .hidden, carrying: true) { world.controller.setSection(.hidden, item: shown) })
        #expect(world.controller.authoredSection(for: "com.example.Juliett:Quit") == .hidden)
    }

    @Test("A folder restore's move the controller refused carries none of its app's absent items")
    func refusedRestoreCarriesNothing() throws {
        let world = try World()
        let xray = World.item("Xray", "X1"), quit = World.item("Xray", "X3"), bravo = World.item("Bravo", "B")
        world.run([xray, quit, bravo])
        world.place(.visible, xray, bravo)
        world.place(.hidden, quit)
        let id = try world.group([xray, quit, bravo])
        world.folder(id, true)
        world.run([xray, bravo])
        world.context.refusesKeys = [xray.canonicalIdentifier]
        GroupFolders.$perAppForTesting.withValue(true) {
            UngroupUndo.ungroup(.user(id), name: "Trio", manager: world.groups, undoManager: world.undoManager)
        }
        #expect(world.section(bravo) == .visible, "Bravo's way back to Visible landed")
        #expect(world.section(xray) == .hidden, "Xray's, to the same section, was refused")
        #expect(world.section(quit) == .hidden, "so its app's absent item stayed with it")
    }

    @Test("While a lock is on, a group's undo steps name no group")
    func groupUndoStepsNameNoGroupWhileALockIsOn() throws {
        let world = try World()
        let one = World.item("Mike", "M"), two = World.item("November", "N")
        world.run([one, two])
        world.place(.visible, one, two)
        let folder = try world.group([one, two])
        try world.lock([.hidden], answering: [])
        LayoutEditUndo.setFolder(true, for: .user(folder), members: [], name: "Secret Duo", manager: world.groups, folders: world.folders, undoManager: world.undoManager)
        #expect(world.isFolder(folder))
        #expect(world.undoManager.undoActionName == String(localized: "Folder Setting"))

        let three = World.item("Oscar", "O"), four = World.item("Papa", "P")
        world.run([one, two, three, four])
        world.place(.visible, three, four)
        let plain = try world.group([three, four])
        UngroupUndo.ungroup(.user(plain), name: "Secret Pair", manager: world.groups, undoManager: world.undoManager)
        #expect(world.undoManager.undoActionName == String(localized: "Ungroup"))
        #expect(UngroupUndo.actionName("Secret Pair") == String(localized: "Ungroup \("Secret Pair")"), "without a lock it names its group")
    }

    @Test("With hiding unavailable, a Folder on that ends another folder is refused before the restore writes anything")
    func hidingUnavailableRefusesBeforeTheRestore() throws {
        let world = try World()
        let (folder, group) = try twoGroups(world)
        let groups = world.groups.snapshot(), before = revisions(world)
        world.hider.unavailableReason = "Unavailable here"
        var declined = 0
        world.folders.setFolder(true, for: .user(group), members: [], declined: { declined += 1 })
        #expect(declined == 1)
        #expect(world.isFolder(folder) && !world.isFolder(group))
        #expect(world.section(Self.bravo) == .hidden, "the other folder's restore didn't run")
        #expect(world.groups.snapshot() == groups)
        #expect(revisions(world) == before)
    }

    @Test("A Folder on whose one answer lets the Ungroup of the folder it ends land first is refused as changed groups")
    func ungroupLandingFirstUnderOneAnswerRefusesFolderOnAsChangedGroups() async throws {
        try await sharedAnswer(ungroupFirst: true)
    }

    @Test("A Folder on checked before the Ungroup sharing its answer is refused while the Ungroup is pending")
    func folderCheckedFirstUnderOneAnswerRefusesOverlap() async throws {
        try await sharedAnswer(ungroupFirst: false)
    }

    /// Swift does not promise an order for the two tasks waiting on the same dialog.
    /// Hold just the second move until the first has reached its observable outcome.
    private func sharedAnswer(ungroupFirst: Bool) async throws {
        let world = try World()
        let (folder, group) = try twoGroups(world)
        try world.lock([.hidden], answering: [])
        world.script.holdsDialog = true
        let (blocked, release) = AsyncStream<Void>.makeStream()
        defer {
            release.finish()
            world.script.abort()
        }
        let pause: @MainActor @Sendable () async -> Void = {
            for await _ in blocked { /* Finishing the stream releases this move. */ }
        }
        var declined = 0
        MoveCapabilityScope.$afterPromptForTesting.withValue(ungroupFirst ? pause : nil) {
            _ = world.folders.setFolder(true, for: .user(group), members: [], declined: { declined += 1 })
        }
        let held = await world.script.waitForHeldPrompt(1)
        try #require(held)
        MoveCapabilityScope.$afterPromptForTesting.withValue(ungroupFirst ? nil : pause) {
            UngroupUndo.ungroup(.user(folder), name: "Duo", manager: world.groups, undoManager: world.undoManager)
        }
        let joined = await world.appState.menuBarManager.revealGate.waitForPromptWaitersForTesting(1)
        try #require(joined)
        world.script.release(.granted)
        let firstFinished = try await eventually {
            ungroupFirst ? world.groups.groupSet.group(id: folder) == nil : declined == 1
        }
        try #require(firstFinished)
        #expect(declined == (ungroupFirst ? 0 : 1))
        #expect(world.isFolder(folder) == !ungroupFirst)
        release.finish()
        let finished = try await eventually { declined == 1 && world.groups.groupSet.group(id: folder) == nil }
        try #require(finished)
        #expect(declined == 1)
        #expect(!world.isFolder(folder))
        #expect(!world.isFolder(group))
        #expect(world.groups.groupSet.group(id: group)?.memberIdentifiers == [Self.appleTwo, Self.zulu].map(\.uniqueIdentifier))
        #expect(world.section(Self.zulu) == .visible && world.section(Self.appleTwo) == .visible)
        #expect(world.script.asked == 1)
        if ungroupFirst {
            #expect(world.appState.layoutFeedback.refusal?.title == GroupFolders.groupsChangedRefusal.title)
        } else {
            #expect(world.appState.layoutFeedback.refusal == nil)
        }
    }

    @Test("A swap begun while Folder on's answer is up refuses it with nothing written")
    func swapDuringPromptRefusesFolderOn() async throws {
        let world = try World()
        let (folder, group) = try twoGroups(world)
        let groups = world.groups.snapshot()
        try world.lock([.hidden], answering: [])
        world.script.holdsDialog = true
        var declined = 0
        world.folders.setFolder(true, for: .user(group), members: [], declined: { declined += 1 })
        await world.settle { world.script.asked == 1 }
        SwapMemory(sectionsBefore: [:], sectionsSwapped: [:], orderBefore: [:]).save()
        defer { SwapMemory.clear() }
        world.script.release(.granted)
        await world.settle { declined == 1 }
        #expect(declined == 1)
        #expect(world.isFolder(folder) && !world.isFolder(group))
        #expect(world.groups.snapshot() == groups)
        #expect(world.section(Self.bravo) == .hidden)
    }

    @Test("A swap begun while the answer is up refuses a Folder on that ends no folder, too")
    func swapDuringPromptRefusesFolderOnThatEndsNothing() async throws {
        let world = try World()
        let deep = World.item("Hotel", "H"), shown = World.item("India", "I")
        world.run([deep, shown])
        world.place(.alwaysHidden, deep)
        world.place(.visible, shown)
        let id = try world.group([deep, shown])
        let groups = world.groups.snapshot()
        try world.lock([.alwaysHidden], answering: [])
        world.script.holdsDialog = true
        var declined = 0
        world.folders.setFolder(true, for: .user(id), members: [], declined: { declined += 1 })
        await world.settle { world.script.asked == 1 }
        SwapMemory(sectionsBefore: [:], sectionsSwapped: [:], orderBefore: [:]).save()
        defer { SwapMemory.clear() }
        world.script.release(.granted)
        await world.settle { declined == 1 }
        #expect(declined == 1)
        #expect(!world.isFolder(id))
        #expect(world.groups.snapshot() == groups)
        #expect(world.section(deep) == .alwaysHidden && world.section(shown) == .visible)
    }

    @Test("Groups changed while Folder on's answer is up refuse it with nothing written")
    func groupsChangedDuringPromptRefusesFolderOn() async throws {
        let world = try World()
        let (folder, group) = try twoGroups(world)
        try world.lock([.hidden], answering: [])
        world.script.holdsDialog = true
        var declined = 0
        world.folders.setFolder(true, for: .user(group), members: [], declined: { declined += 1 })
        await world.settle { world.script.asked == 1 }
        world.groups.rename(.user(group), to: "Renamed", members: [Self.appleTwo, Self.zulu])
        let renamed = world.groups.snapshot()
        world.script.release(.granted)
        await world.settle { declined == 1 }
        #expect(declined == 1)
        #expect(world.isFolder(folder) && !world.isFolder(group))
        #expect(world.groups.snapshot() == renamed)
        #expect(world.section(Self.bravo) == .hidden)
    }

    @Test("A move its answer no longer covers, one item having gone behind another lock meanwhile, refuses Folder on whole")
    func coverageLostDuringPromptRefusesFolderOn() async throws {
        let world = try World()
        let (folder, group) = try twoGroups(world)
        try world.lock([.hidden, .alwaysHidden], answering: [])
        world.script.holdsDialog = true
        var declined = 0
        world.folders.setFolder(true, for: .user(group), members: [], declined: { declined += 1 })
        await world.settle { world.script.asked == 1 }
        world.controller.setSection(.alwaysHidden, item: Self.zulu)
        world.script.release(.granted)
        await world.settle { declined == 1 }
        #expect(declined == 1)
        #expect(world.isFolder(folder) && !world.isFolder(group))
        #expect(world.section(Self.bravo) == .hidden)
        #expect(world.section(Self.appleTwo) == .visible)
        #expect(world.appState.layoutFeedback.refusal?.title == GroupFolders.groupsChangedRefusal.title, "the person who answered is told")
    }

    // MARK: Plans that changed during the answer (wringer 02#10, R475 S1)

    @Test("An item of the group's app that comes onto the bar during Folder on's answer refuses it before anything is written")
    func siblingGoingLiveDuringPromptRefusesFolderOn() async throws {
        let world = try World()
        let (folder, group) = try twoGroups(world)
        // Zulu's other item isn't on the bar; it's recorded in Always Hidden, which Per-app (off) wouldn't carry.
        let zuluTwo = World.item("Zulu", "Z2")
        world.controller.setSection(.alwaysHidden, identifier: zuluTwo.uniqueIdentifier)
        let groups = world.groups.snapshot(), before = revisions(world)
        try world.lock([.hidden, .alwaysHidden], answering: [])
        world.script.holdsDialog = true
        var declined = 0
        world.folders.setFolder(true, for: .user(group), members: [], declined: { declined += 1 })
        await world.settle { world.script.asked == 1 }
        world.run([Self.apple, Self.appleTwo, Self.bravo, Self.zulu, zuluTwo])
        world.script.release(.granted)
        await world.settle { declined == 1 }
        await world.settle()
        #expect(declined == 1)
        #expect(world.isFolder(folder) && !world.isFolder(group))
        #expect(world.section(Self.bravo) == .hidden, "the other folder's restore didn't run")
        #expect(world.groups.snapshot() == groups)
        #expect(revisions(world) == before)
        #expect(world.script.asked == 1)
    }

    @Test("A member of another folder that comes onto the bar during Folder on's answer refuses it, asking nothing more")
    func otherFoldersMemberGoingLiveRefusesFolderOn() async throws {
        let world = try World()
        // Folder F2 holds Zulu's other item and Kilo, in Hidden; Zulu's item then quits.
        let zuluTwo = World.item("Zulu", "Z2"), kilo = World.item("Kilo", "K")
        world.run([zuluTwo, kilo])
        world.place(.visible, zuluTwo, kilo)
        let other = try world.group([zuluTwo, kilo])
        world.folder(other, true)
        try #require(world.isFolder(other) && world.section(zuluTwo) == .hidden)
        let (folder, group) = try twoGroups(world)
        let groups = world.groups.snapshot(), before = revisions(world)
        try world.lock([.hidden], answering: [])
        world.script.holdsDialog = true
        var declined = 0
        world.folders.setFolder(true, for: .user(group), members: [], declined: { declined += 1 })
        await world.settle { world.script.asked == 1 }
        // Back on the bar, it would join G with its app and end F2, whose restore the answer doesn't cover.
        world.run([Self.apple, Self.appleTwo, Self.bravo, Self.zulu, zuluTwo])
        world.script.release(.granted)
        await world.settle { declined == 1 }
        await world.settle()
        #expect(declined == 1)
        #expect(world.script.asked == 1)
        #expect(world.isFolder(other) && world.isFolder(folder) && !world.isFolder(group))
        #expect(world.groups.snapshot() == groups)
        #expect(revisions(world) == before)
    }

    @Test("Add to a folder whose joining item moved during the answer is refused, its apps' items left where they were")
    func joinRefusedWhenItsItemMovedDuringPrompt() async throws {
        let world = try World()
        let xray = World.item("Xray", "X"), yankee = World.item("Yankee", "Y")
        let joining = World.item("Golf", "G1"), sibling = World.item("Golf", "G2")
        world.run([xray, yankee, joining, sibling])
        world.place(.visible, xray, yankee)
        let folder = try world.group([xray, yankee])
        world.folder(folder, true)
        world.place(.hidden, joining)
        world.place(.alwaysHidden, sibling)
        let groups = world.groups.snapshot()
        try world.lock([.alwaysHidden], answering: [])
        world.script.holdsDialog = true
        var landed: Bool?
        world.folders.join([joining], into: folder, manager: world.groups, actionName: "Add to Folder", undoManager: world.undoManager) { landed = $0 }
        await world.settle { world.script.asked == 1 }
        // Planned to take Golf's other item to Hidden; joining is in Visible now.
        world.place(.visible, joining)
        let before = revisions(world)
        world.script.release(.granted)
        await world.settle { landed != nil }
        #expect(landed == false)
        #expect(world.script.asked == 1)
        #expect(world.groups.snapshot() == groups)
        #expect(world.section(sibling) == .alwaysHidden)
        #expect(revisions(world) == before)
        #expect(!world.undoManager.canUndo)
    }

    @Test("Add to a folder that stopped being one during the answer is refused, and the folder its edit would end stays")
    func joinRefusedWhenFolderTurnedOffDuringPrompt() async throws {
        let world = try World()
        let xray = World.item("Xray", "X"), yankee = World.item("Yankee", "Y")
        let juliett = World.item("Juliett", "J"), mike = World.item("Mike", "M")
        world.run([xray, yankee, juliett, mike])
        // F's members were in Hidden already, so its Folder off moves nothing and asks nothing.
        world.place(.hidden, xray, yankee)
        let folder = try world.group([xray, yankee])
        world.folder(folder, true)
        world.place(.visible, juliett, mike)
        let other = try world.group([juliett, mike])
        world.folder(other, true)
        try #require(world.isFolder(folder) && world.isFolder(other) && world.section(mike) == .hidden)
        try world.lock([.hidden], answering: [])
        world.script.holdsDialog = true
        var landed: Bool?
        // Juliett leaving F2 ends it, and F2's restore of Mike out of locked Hidden asks.
        world.folders.join([juliett], into: folder, manager: world.groups, actionName: "Add to Folder", undoManager: world.undoManager) { landed = $0 }
        await world.settle { world.script.asked == 1 }
        world.folder(folder, false)
        await world.settle { !world.isFolder(folder) }
        try #require(!world.isFolder(folder), "F's Folder off landed while the answer was up")
        world.script.release(.granted)
        await world.settle { landed != nil }
        #expect(landed == false)
        #expect(world.script.asked == 1)
        #expect(world.isFolder(other))
        #expect(world.groups.groupSet.group(id: folder)?.contains(juliett.uniqueIdentifier) == false)
        #expect(world.section(mike) == .hidden)
    }

    @Test("Inside a transaction, a folder restore its answer doesn't cover is refused, never asked about")
    func restoreInsideATransactionNeverAsks() async throws {
        let world = try World()
        let one = World.item("Kilo", "K"), two = World.item("Lima", "L")
        world.run([one, two])
        world.place(.visible, one, two)
        let id = try world.group([one, two])
        world.folder(id, true)
        try #require(world.section(one) == .hidden)
        try world.lock([.hidden], answering: [.granted])
        GroupFolders.inTransaction = true
        UngroupUndo.ungroup(.user(id), name: "Pair", manager: world.groups, undoManager: world.undoManager)
        // The guard is read synchronously inside the Ungroup, so the process-wide flag is never held across an await.
        GroupFolders.inTransaction = false
        await world.settle()
        #expect(world.script.asked == 0)
        #expect(world.isFolder(id))
        #expect(world.section(one) == .hidden && world.section(two) == .hidden)
    }

    // MARK: Landing

    @Test("A Folder on that ends another folder asks once for both; its Folder off then puts back what it noted")
    func combinedDissolveAndFolderOnPromptsOnceAndFolderOffRestoresPriorSections() async throws {
        let world = try World()
        let (folder, group) = try twoGroups(world)
        // Zulu waits in locked Always Hidden, so G's own move asks as well as F's restore: one answer covers both.
        world.place(.alwaysHidden, Self.zulu)
        try world.lock([.hidden, .alwaysHidden], answering: [.granted, .granted])
        world.folder(group, true)
        await world.settle { world.isFolder(group) }
        #expect(world.script.asked == 1)
        #expect(!world.isFolder(folder))
        #expect(world.section(Self.bravo) == .visible, "the other folder's member went back")
        #expect(world.section(Self.appleTwo) == .hidden && world.section(Self.zulu) == .hidden)

        world.folder(group, false)
        await world.settle { !world.isFolder(group) }
        #expect(world.script.asked == 2)
        #expect(world.section(Self.appleTwo) == .visible && world.section(Self.zulu) == .alwaysHidden)
    }

    @Test("Folder on for a group whose apps aren't running lands, with nothing to move and nothing to ask")
    func quitAppsFolderOnLandsWithoutAMove() throws {
        let world = try World()
        let one = World.item("Kilo", "K"), two = World.item("Lima", "L")
        world.run([one, two])
        world.place(.visible, one, two)
        let id = try world.group([one, two])
        world.run([])
        try world.lock([.hidden], answering: [])
        var completed = 0
        world.folders.setFolder(true, for: .user(id), members: [], completion: { _, _, _ in completed += 1 })
        #expect(completed == 1)
        #expect(world.isFolder(id))
        #expect(world.script.asked == 0)
    }
}
