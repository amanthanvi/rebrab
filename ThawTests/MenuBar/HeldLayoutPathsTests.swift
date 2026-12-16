//
//  HeldLayoutPathsTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Observation
import Testing
@testable import Thaw
import ThawUI

/// #474, the review round: the record in use comes from the controller's own defaults, Layout's own moves, Swap Back and
/// the trade back refuse first, Set Aside ends the active profile and places the new icons that waited, kept questions'
/// clocks stand still, and both notices follow the hold. Injected defaults, scratch folders, stub movers; no window.
@MainActor
@Suite("A held saved layout's paths", .serialized, .scratchDefaults)
struct HeldLayoutPathsTests {
    private let suites = ScratchSuites(prefix: "HeldLayoutPathsTests")
    private static let c = HeldLayoutWorld.item("c", "C")
    private static let hiddenOrder = ["hidden": [c.uniqueIdentifier]]

    private static func scratchFolder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "HeldLayoutPathsTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    /// A swap left on from before: its memory, and the flag.
    private static func swapLeftOn(_ manager: MenuBarManager) {
        var memory = SwapMemory(
            sectionsBefore: [c.uniqueIdentifier: "hidden"], sectionsSwapped: [c.uniqueIdentifier: "visible"], orderBefore: hiddenOrder
        )
        memory.phase = .swapped
        memory.save()
        manager.swap.isSwapped = true
    }

    private static var swapBytes: Data? {
        Defaults.store.data(forKey: SwapMemory.defaultsKey)
    }

    // MARK: The record in use (ruling 1)

    @Test("The record in use is the saved order in the controller's own defaults, kept as stored; the mirror leaves it")
    func standInReadsItsOwnDefaults() throws {
        let order = ["hidden": [Self.c.uniqueIdentifier], "floating": ["com.example.f:F"]]
        let held = try HeldLayoutWorld(savedOrder: order)
        #expect(held.context.savedSectionOrder.isEmpty, "as in the app when the controller is made")

        #expect(held.controller.sectionAssignment[Self.c.canonicalIdentifier] == .hidden)
        #expect(held.controller.recordHold?.savedOrderAtLaunch == order)

        held.appState.itemManager.adoptMirroredOrder(["visible": [Self.c.uniqueIdentifier]], controller: held.controller)
        #expect(SavedSectionOrderDefaults.read(from: held.defaults) == order, "a key this build doesn't know included")
        #expect(held.bytes == HeldLayoutWorld.broken)
    }

    // MARK: Layout's own moves (ruling 2)

    @Test("The selection's Move to runs no mover and shows the held line, not a retry")
    func selectionMoveIsRefusedFirst() async throws {
        let held = try HeldLayoutWorld(savedOrder: Self.hiddenOrder)
        let actions = LayoutSelectionActions(selection: LayoutSelectionModel(announce: { _ in }), appState: held.appState)
        let command = LayoutBatchMove(itemIDs: [Self.c.uniqueIdentifier], section: .visible, placement: .end)
        var calls = 0, moved = false

        await actions.performMove(command, restoring: [], keepsSelection: false, onMoved: { _ in moved = true }) { _ in
            calls += 1
            return .refused(.moveRefused)
        }

        #expect(calls == 0 && !moved)
        #expect(held.appState.layoutFeedback.refusal?.title == HeldLayoutText.layoutRefusal.title)
        #expect(held.appState.layoutFeedback.refusal?.message == HeldLayoutText.layoutRefusal.message)
    }

    @Test("Sort is refused before it reads or writes anything, and says why")
    func sortIsRefusedFirst() throws {
        let held = try HeldLayoutWorld(savedOrder: Self.hiddenOrder)
        let record = held.controller.record
        held.appState.itemManager.sortItems(in: .hidden, direction: .descending)
        #expect(held.appState.layoutFeedback.refusal?.title == HeldLayoutText.layoutRefusal.title)
        #expect(held.controller.record == record)
    }

    @Test("A tile's Move to shows Layout's held line, never reaches Search's move, and asks nothing")
    func tileMenuIsRefusedFirst() throws {
        let held = try HeldLayoutWorld(savedOrder: Self.hiddenOrder)
        try held.lock()
        held.world.seat([Self.c], in: .hidden)
        let entry = LayoutBarItemMenu.moveEntry(for: Self.c, appState: held.appState)
        let visible = try #require(entry.submenu?.items.first { $0.title == MenuBarSectionName.visible.localizedName } as? ClosureMenuItem)
        let record = MenuBarSearchItemActions.MoveResultRecord()

        MenuBarSearchItemActions.$resultsForTesting.withValue(record) { _ = visible.target?.perform(visible.action) }

        #expect(record.shown.isEmpty)
        #expect(held.appState.layoutFeedback.refusal?.title == HeldLayoutText.layoutRefusal.title)
        #expect(held.script.asked == 0)
    }

    // MARK: A swap left on from before (ruling 3)

    @Test("Swap Back, pressed, asks nothing and says how to end the swap")
    func swapBackPressAsksNothing() throws {
        let held = try HeldLayoutWorld()
        try held.lock()
        let manager = held.appState.menuBarManager
        Self.swapLeftOn(manager)
        let bytes = Self.swapBytes
        var said: [String] = [], toggled = false

        let started = manager.requestSwap(appState: held.appState, toggle: { toggled = true; return true }, refuseHeld: { said.append($0) })

        #expect(!started && !toggled)
        #expect(said == [HeldLayoutText.swapRefused(newer: false, back: true)])
        #expect(held.script.asked == 0)
        #expect(Self.swapBytes == bytes && manager.isSwapped)
    }

    @Test("Swap Back itself settles, prepares and writes nothing, before its memory is read")
    func swapBackWritesNothing() throws {
        let held = try HeldLayoutWorld()
        let manager = held.appState.menuBarManager
        Self.swapLeftOn(manager)
        let bytes = Self.swapBytes
        let authorization = try #require(manager.revealGate.immediateSwapAuthorization())
        var env = SwapEnvironment.live(appState: held.appState, manager: manager, authorization: authorization)
        var said: [String] = []
        env.show = { _, text in said.append(text) }

        #expect(!manager.swap.toggle(env))

        #expect(said == [HeldLayoutText.swapRefused(newer: false, back: true)])
        #expect(Self.swapBytes == bytes && manager.isSwapped && !manager.isSwapInFlight)
    }

    @Test("The trade back keeps a saved swap first, unchanged, naming Set Aside, a newer version's memory too")
    func tradeBackIsRefusedFirst() async throws {
        let held = try HeldLayoutWorld()
        let manager = held.appState.menuBarManager
        Self.swapLeftOn(manager)
        let bytes = Self.swapBytes

        #expect(await manager.tradeSwapBack(appState: held.appState) == .refused(HeldLayoutText.tradeBackRefused(newer: false)))
        #expect(Self.swapBytes == bytes && manager.isSwapped)

        let newer = Data(#"{"version":99}"#.utf8)
        Defaults.store.set(newer, forKey: SwapMemory.defaultsKey)
        #expect(await manager.tradeSwapBack(appState: held.appState) == .refused(HeldLayoutText.tradeBackRefused(newer: false)))
        #expect(Self.swapBytes == newer)
    }

    // MARK: Set Aside (rulings 4 to 6)

    @Test("Set Aside ends the profile kept active at launch, so the next edit saves nothing into it")
    func setAsideEndsTheActiveProfile() async throws {
        let directory = try ProfileTestDirectory.make(seeding: ["Work"])
        defer { try? FileManager.default.removeItem(at: directory) }
        let held = try HeldLayoutWorld(savedOrder: Self.hiddenOrder, profiles: directory)
        let profiles = held.appState.profileManager
        let id = try #require(profiles.profiles.first?.id)
        profiles.activeProfileID = id
        let before = try profiles.loadProfile(id: id).modifiedAt
        let keeper = ProfileLayoutKeeper(
            profileManager: profiles, itemManager: held.appState.itemManager,
            groupManager: MenuBarItemGroupManager(scratch: .empty), sleep: { _ in /* At once. */ }
        )
        let folder = Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        try held.appState.menuBarManager.setAsideHeldLayout(in: folder)
        keeper.noteUserLayoutChange()
        for _ in 0 ..< 20 {
            await Task.yield()
        }

        #expect(profiles.activeProfileID == nil)
        #expect(keeper.awaitingReadableBar == nil)
        #expect(try profiles.loadProfile(id: id).modifiedAt == before)
    }

    @Test("A new icon that arrives while held waits, kept for the next launch, and Set Aside places it by New Items")
    func arrivalWaitsThenIsPlaced() throws {
        let held = try HeldLayoutWorld()
        let key = "com.example.n:N"
        let arrival = NewIconArrivals.Placement(identifier: key, section: .hidden, isNewApp: false)

        NewIconSectionFollower.place(arrival, appState: held.appState, controller: held.controller)
        NewIconSectionFollower.place(arrival, appState: held.appState, controller: held.controller)
        NewIconSectionFollower.placeHeldArrivals(appState: held.appState)

        #expect(held.controller.sectionAssignment[key] == nil)
        #expect(NewIconSectionFollower.heldArrivals() == [arrival], "kept once, in defaults, while held")
        #expect(held.bytes == HeldLayoutWorld.broken)

        let folder = Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try held.appState.menuBarManager.setAsideHeldLayout(in: folder)

        #expect(held.controller.sectionAssignment[key] == .hidden)
        #expect(NewIconSectionFollower.heldArrivals().isEmpty)
    }

    @Test("A question kept across held launches shows no dot and doesn't lapse; afterwards it counts down from where it stood")
    func keptQuestionsClockStands() throws {
        let defaults = try #require(suites.make())
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var inbox = ArrivalInbox()
        // An hour from lapsing when the hold is first seen.
        let asked = inbox.ask(about: "com.example.n:N", at: start.addingTimeInterval(3600 - ArrivalInbox.lifetime))
        #expect(asked)
        inbox.save(to: defaults)
        let state = HeldClock(now: start)
        var environment = ArrivalTriage.Environment(
            mode: { .ask }, running: { ["com.example.n"] }, isListed: { _ in true }, movedByUser: { _, _ in false },
            assign: { _, _ in nil }, place: { _, _, _ in nil }, defaults: defaults
        )
        environment.now = { state.now }
        environment.layoutHeld = { state.held }
        environment.sleep = { _ in try? await Task.sleep(for: .seconds(3600)) }

        let first = ArrivalTriage()
        first.start(environment)
        #expect(first.inbox.questions.count == 1 && !first.isWaiting, "no dot while held")
        first.stop()

        state.now = start.addingTimeInterval(2 * 86400)
        let second = ArrivalTriage()
        second.start(environment)
        defer { second.stop() }
        #expect(second.inbox.questions.count == 1, "a later held launch lapses nothing")

        state.now = start.addingTimeInterval(3 * 86400)
        state.held = false
        second.layoutReleased()
        second.tidy()
        #expect(second.inbox.questions.count == 1 && second.isWaiting, "an hour still to go")

        state.now = state.now.addingTimeInterval(3601)
        second.tidy()
        #expect(second.inbox.isEmpty)
    }

    @Test("Both notices follow the hold: Set Aside in one ends it for the other, and a second Set Aside says nothing")
    func noticesFollowTheHold() throws {
        let held = try HeldLayoutWorld(savedOrder: Self.hiddenOrder)
        let manager = held.appState.menuBarManager
        let redraws = Redraws()
        withObservationTracking { _ = manager.layoutHold } onChange: { redraws.count += 1 }
        let folder = Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let first = UnreadableSectionLayoutNotice.outcome { try manager.setAsideHeldLayout(in: folder) }
        #expect(first.copy != nil && first.error == nil)
        #expect(redraws.count == 1, "the other notice redraws")
        #expect(manager.layoutHold == nil)

        let second = UnreadableSectionLayoutNotice.outcome { try manager.setAsideHeldLayout(in: folder) }
        #expect(second.copy == nil && second.error == nil, "nothing false")
        #expect(try manager.setAsideHeldLayout(in: folder) == nil, "with nothing held, Set Aside is a quiet no-op: it throws nothing")
    }

    @Test("Set Aside's errors each say what failed: a copy that wasn't made, or a save that was refused")
    func setAsideErrorsAreHonest() {
        let copy = UnreadableSectionLayoutNotice.outcome { throw SetAsideCopy.Failure.writeFailed }
        #expect(copy.copy == nil && copy.error == HeldLayoutText.setAsideFailure)
        let save = UnreadableSectionLayoutNotice.outcome { throw RebrabSectionController.RecordSetAsideRefusal.saveFailed }
        #expect(save.copy == nil && save.error == HeldLayoutText.setAsideSaveFailure)
        #expect(HeldLayoutText.setAsideSaveFailure != HeldLayoutText.setAsideFailure)
        let elsewhere = UnreadableSectionLayoutNotice.outcome { throw RebrabSectionController.RecordSetAsideRefusal.settingsProcess }
        #expect(elsewhere.error == HeldLayoutText.setAsideNotDone)
    }

    // MARK: Outside Layout (ruling 7)

    @Test("Outside Layout the notice reads the hold from the app's controller, or in the Settings process from the bytes")
    func elsewhereNoticeReadsTheHold() throws {
        let defaults = try #require(suites.make())
        #expect(HeldLayoutElsewhereNotice.heldNewer(hold: nil, isSettingsProcess: true, defaults: defaults) == nil)
        defaults.set(HeldLayoutWorld.broken, forKey: SectionLayoutRecord.defaultsKey)
        #expect(HeldLayoutElsewhereNotice.heldNewer(hold: nil, isSettingsProcess: true, defaults: defaults) == false)
        #expect(HeldLayoutElsewhereNotice.heldNewer(hold: nil, isSettingsProcess: false, defaults: defaults) == nil, "the app asks its controller")
        defaults.set(Data(#"{"version":2}"#.utf8), forKey: SectionLayoutRecord.defaultsKey)
        #expect(HeldLayoutElsewhereNotice.heldNewer(hold: nil, isSettingsProcess: true, defaults: defaults) == true)

        let held = try HeldLayoutWorld()
        #expect(HeldLayoutElsewhereNotice.heldNewer(hold: held.appState.menuBarManager.layoutHold, isSettingsProcess: false) == false)
    }

    // MARK: The re-check (rulings-r2)

    @Test("Set Aside places an arrival that waited, but leaves one the record in use has assigned since")
    func setAsideLeavesALaterPlacement() throws {
        let placed = HeldLayoutWorld.item("p", "P"), waiting = HeldLayoutWorld.item("w", "W")
        // Another build put P in Visible after it arrived here: the saved order the record in use comes from lists it.
        let held = try HeldLayoutWorld(savedOrder: ["visible": [placed.uniqueIdentifier]])
        let arrivals = [placed, waiting].map { NewIconArrivals.Placement(identifier: $0.uniqueIdentifier, section: .hidden, isNewApp: false) }
        try Defaults.store.set(JSONEncoder().encode(arrivals), forKey: NewIconSectionFollower.heldArrivalsKey)
        let folder = Self.scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        try held.appState.menuBarManager.setAsideHeldLayout(in: folder)

        #expect(held.controller.sectionAssignment[SectionLayoutRecord.key(placed.uniqueIdentifier)] == .visible, "where the person put it")
        #expect(held.controller.sectionAssignment[SectionLayoutRecord.key(waiting.uniqueIdentifier)] == .hidden)
        #expect(NewIconSectionFollower.heldArrivals().isEmpty)
    }

    @Test("At a launch that reads the layout, the icons that waited are placed once the bar lists them, and one placed since stays")
    func nextLaunchPlacesAfterTheListing() async throws {
        let placed = HeldLayoutWorld.item("p", "P"), waiting = HeldLayoutWorld.item("w", "W")
        // A record this build reads, in which another build has put P in Visible since: nothing is held.
        var record = SectionLayoutRecord()
        _ = record.setSection(.visible, identifier: placed.uniqueIdentifier)
        let world = try HeldLayoutWorld(bytes: JSONEncoder().encode(record))
        try #require(world.appState.menuBarManager.layoutHold == nil)
        let arrivals = [placed, waiting].map { NewIconArrivals.Placement(identifier: $0.uniqueIdentifier, section: .hidden, isNewApp: false) }
        try Defaults.store.set(JSONEncoder().encode(arrivals), forKey: NewIconSectionFollower.heldArrivalsKey)
        let follower = NewIconSectionFollower()
        defer { follower.stop() }
        // No bar to read: the follower's baseline reads none.
        let observation = BarObservation()
        observation.source = { nil }
        BarObservation.$shared.withValue(observation) { follower.start(appState: world.appState) }
        let key = SectionLayoutRecord.key(waiting.uniqueIdentifier)
        for _ in 0 ..< 50 {
            await Task.yield()
        }
        #expect(world.controller.sectionAssignment[key] == nil, "not before the bar is listed")
        #expect(NewIconSectionFollower.heldArrivals().count == 2)

        world.world.seat([placed, waiting])
        for _ in 0 ..< 500 where world.controller.sectionAssignment[key] == nil {
            await Task.yield()
        }

        #expect(world.controller.sectionAssignment[key] == .hidden)
        #expect(world.controller.sectionAssignment[SectionLayoutRecord.key(placed.uniqueIdentifier)] == .visible)
        #expect(NewIconSectionFollower.heldArrivals().isEmpty)
    }

    @Test("Layout and its pop-out share one Organize at a time")
    func organizeInBothWindows() async throws {
        let world = LayoutEditorWorld()
        let target = LayoutEditTarget(displayUUID: "D1", displayID: 1, sessionSpaceID: 13, spaceKey: "S13", displayName: "Display", spaceName: nil)
        let model = LayoutDashboardModel(readTarget: { target })
        let feedback = world.appState.layoutFeedback
        feedback.announce = { _, _ in /* No VoiceOver in a test. */ }
        var runs = 0
        let run: @MainActor (AppState) async -> OrganizeRun.Outcome = { _ in
            runs += 1
            return .alreadyInOrder(unchecked: 0)
        }

        LayoutDashboardModel.organize(appState: world.appState, run: run)
        #expect(feedback.isOrganizing)
        LayoutDashboardModel.organize(model, appState: world.appState, run: run)
        #expect(try await eventually { !feedback.isOrganizing })
        #expect(runs == 1)
        LayoutDashboardModel.organize(model, appState: world.appState, run: run)
        #expect(try await eventually { !feedback.isOrganizing })
        #expect(runs == 2)
    }

    @Test("Both Organize buttons refuse a held layout before running or registering undo", arguments: [true, false])
    func organizeIsRefusedFirst(inDashboard: Bool) async throws {
        let held = try HeldLayoutWorld(savedOrder: Self.hiddenOrder)
        let target = LayoutEditTarget(displayUUID: "D1", displayID: 1, sessionSpaceID: 13, spaceKey: "S13", displayName: "Display", spaceName: nil)
        let model = LayoutDashboardModel(readTarget: { target })
        var runs = 0

        LayoutDashboardModel.organize(inDashboard ? model : nil, appState: held.appState) { _ in
            runs += 1
            return .alreadyInOrder(unchecked: 0)
        }
        for _ in 0 ..< 20 {
            await Task.yield()
        }

        #expect(runs == 0)
        #expect(!held.appState.layoutFeedback.isOrganizing)
        #expect(!held.appState.layoutUndo.canUndo)
        #expect(held.appState.layoutFeedback.refusal?.title == HeldLayoutText.layoutRefusal.title)
    }

    @Test("While held, the batch executor refuses by itself, quietly: nothing is committed or posted")
    func executorRefusesWhileHeld() async throws {
        let held = try HeldLayoutWorld(savedOrder: Self.hiddenOrder)
        held.world.seat([Self.c], in: .hidden)
        var executor = LayoutBatchMoveExecutor(appState: held.appState)
        var commits = 0, notes = 0
        executor.commit = { _ in
            commits += 1
            return true
        }
        executor.noteUserInput = { _ in notes += 1 }

        let outcome = await executor.run(LayoutBatchMove(itemIDs: [Self.c.uniqueIdentifier], section: .visible, placement: .end))

        #expect(outcome == .refused(.layoutUnreadable(newer: false)))
        #expect(commits == 0 && notes == 0)
        #expect(held.appState.layoutFeedback.refusal == nil, "quiet: the entry that called it posts Layout's line")
        #expect(held.bytes == HeldLayoutWorld.broken)
    }

    // MARK: Nits

    @Test("The profile keeper keeps nothing when it can't read the hold")
    func keeperFailsClosed() async throws {
        let directory = try ProfileTestDirectory.make(seeding: ["Work"])
        defer { try? FileManager.default.removeItem(at: directory) }
        let profiles = ProfileManager(profilesDirectory: directory)
        let id = try #require(profiles.profiles.first?.id)
        profiles.activeProfileID = id
        let before = try profiles.loadProfile(id: id).modifiedAt
        let itemManager = MenuBarItemManager(defaultsStore: suites.store())
        let keeper = ProfileLayoutKeeper(
            profileManager: profiles, itemManager: itemManager,
            groupManager: MenuBarItemGroupManager(scratch: .empty), sleep: { _ in /* At once. */ }
        )

        keeper.noteUserLayoutChange()
        for _ in 0 ..< 20 {
            await Task.yield()
        }

        #expect(keeper.awaitingReadableBar == nil)
        #expect(try profiles.loadProfile(id: id).modifiedAt == before)
    }
}

/// The time and whether the triage's layout is held, changed by the test.
@MainActor
private final class HeldClock {
    var now: Date
    var held = true

    init(now: Date) {
        self.now = now
    }
}

/// How often an observation fired.
private final class Redraws: @unchecked Sendable {
    var count = 0
}
