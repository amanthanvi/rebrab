//
//  HeldLayoutAppTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import Testing
@testable import Thaw

/// An app state whose section controller holds a saved layout it can't read (#474), over injected defaults, with its
/// folders set up. Nothing reaches the menu bar: the hider only records plans, the folders' cache pass isn't run, and
/// Layout's announcements and every HUD are taken by the test.
@MainActor
final class HeldLayoutWorld {
    @MainActor
    final class Context: SectionControlContext {
        weak var appState: AppState?
        var savedSectionOrder: [String: [String]] = [:]

        var liveItems: [MenuBarItem] {
            appState?.itemManager.managedItems ?? []
        }

        var tempShowInterval: TimeInterval {
            1
        }

        var lockedSections: Set<MenuBarSectionName> {
            appState?.menuBarManager.revealGate.lockedSections ?? []
        }

        func allowsMove(_ keys: [String], to section: MenuBarSectionName) -> Bool {
            appState?.menuBarManager.revealGate.allowsMove(keys, to: section) ?? true
        }

        func isMenuOpen(forItem _: String) async -> Bool {
            false
        }

        func hidingDidChange() { /* Nothing follows here. */ }
        func revealWillStart(alreadyRevealed _: Bool) { /* Nothing follows here. */ }
        func restoreOrder(revealing _: MenuBarSectionName) async { /* Nothing follows here. */ }
        func orderDidCommit() { /* Nothing follows here. */ }
    }

    /// Object-shaped bytes that don't decode.
    static let broken = Data(#"{"assignment":{"com.example.a:A":"hidden""#.utf8)

    let world: LayoutEditorWorld
    let context = Context()
    /// The app state's own defaults, which the controller reads too, as the app's both read the standard ones.
    let defaults: UserDefaults
    let controller: RebrabSectionController
    let script = RevealLockScript()
    let clock = RevealLockClock()

    var appState: AppState {
        world.appState
    }

    var folders: GroupFolders {
        appState.groupFolders
    }

    /// The saved layout holds bytes, and the saved order savedOrder, which the record in use is made from. As in the app,
    /// the context has no saved order yet when the controller is made: the item manager loads it later. With profiles,
    /// the app state's profiles are that folder's.
    init(bytes: Data = HeldLayoutWorld.broken, savedOrder: [String: [String]] = [:], profiles: URL? = nil) throws {
        world = ProfileManager.$directoryOverride.withValue(profiles) { LayoutEditorWorld() }
        defaults = world.appState.itemManager.defaultsStore
        defaults.set(bytes, forKey: SectionLayoutRecord.defaultsKey)
        if !savedOrder.isEmpty { defaults.set(savedOrder, forKey: SavedSectionOrderDefaults.key) }
        controller = RebrabSectionController(context: context, hider: RevealRoomWiringTests.Hider(), defaults: defaults, ownBundleIDs: [])
        context.appState = world.appState
        world.appState.menuBarManager.sectionController = controller
        world.appState.menuBarManager.appState = world.appState
        world.appState.itemManager.appState = world.appState
        world.appState.layoutFeedback.announce = { _, _ in /* No VoiceOver in a test. */ }
        world.appState.groupFolders.performSetup(with: world.appState)
        world.appState.groupFolders.refreshCache = { _ in /* No cache pass in a test. */ }
    }

    /// Makes appState's section controller one that holds bytes in the app state's own defaults, for a test with views of
    /// its own (Layout's bars).
    @discardableResult
    static func hold(_ appState: AppState, bytes: Data = HeldLayoutWorld.broken) -> RebrabSectionController {
        let defaults = appState.itemManager.defaultsStore
        defaults.set(bytes, forKey: SectionLayoutRecord.defaultsKey)
        let context = Context()
        context.appState = appState
        let controller = RebrabSectionController(context: context, hider: RevealRoomWiringTests.Hider(), defaults: defaults, ownBundleIDs: [])
        appState.menuBarManager.sectionController = controller
        return controller
    }

    /// An item of app com.example.<app>, owned by the test process.
    static func item(_ app: String, _ title: String) -> MenuBarItem {
        LayoutEditorWorld.item(MenuBarItemTag(namespace: .string("com.example.\(app)"), title: title, instanceIndex: 0))
    }

    /// Locks sections behind a scripted Touch ID, from here on.
    func lock(_ sections: [MenuBarSectionName] = [.hidden]) throws {
        let gate = try RevealLockFixture.gate(script, clock, RevealLockFixture.defaults(), locking: sections)
        appState.menuBarManager.revealGate = gate
        gate.attach(appState.menuBarManager)
    }

    var bytes: Data? {
        defaults.data(forKey: SectionLayoutRecord.defaultsKey)
    }
}

/// #474: while the saved layout is held, every path that would change it refuses before it asks, backs up or edits
/// anything, and says why on its own surface, naming nothing.
@MainActor
@Suite("A held saved layout in the app", .serialized, .scratchDefaults)
struct HeldLayoutAppTests {
    private static let c = HeldLayoutWorld.item("c", "C")
    private static let hiddenOrder = ["hidden": [c.uniqueIdentifier]]

    // MARK: The gate (layer 1)

    @Test("The gate asks nothing and runs nothing while the layout is held, even out of a locked section")
    func gateRefusesBeforeAsking() async throws {
        let held = try HeldLayoutWorld(savedOrder: Self.hiddenOrder)
        try held.lock()
        let gate = held.appState.menuBarManager.revealGate
        let targets = [Self.c.uniqueIdentifier: MenuBarSectionName.visible]
        #expect(gate.needsMoveAuthorization(moving: targets), "the move would ask, were it not held")

        var ran = false, refused = 0
        let result: Bool? = await gate.withMoveAuthorization(moving: targets) { ran = true; return true }
        gate.authorizingMove(moving: targets, refused: { refused += 1 }) { ran = true }

        #expect(result == nil && !ran && refused == 1)
        #expect(held.script.asked == 0)
    }

    @Test("Search's Move to shows the held line in place of its result and asks nothing")
    func searchMoveShowsTheHeldLine() async throws {
        let held = try HeldLayoutWorld(savedOrder: Self.hiddenOrder)
        try held.lock()
        held.world.seat([Self.c], in: .hidden)
        let record = MenuBarSearchItemActions.MoveResultRecord()

        let moved = await MenuBarSearchItemActions.$resultsForTesting.withValue(record) {
            await MenuBarSearchItemActions.performMove(Self.c, to: .visible, appState: held.appState)
        }

        #expect(!moved)
        #expect(record.shown.map(\.text) == [HeldLayoutText.moveRefused(newer: false)])
        #expect(held.script.asked == 0)
        #expect(held.bytes == HeldLayoutWorld.broken)
    }

    @Test("A rebrab:// move is refused with its own error, before anything runs")
    func launcherMoveIsRefused() async throws {
        let held = try HeldLayoutWorld(savedOrder: Self.hiddenOrder)
        try held.lock()
        var ran = false
        let move = LayoutBatchMove(itemIDs: [Self.c.uniqueIdentifier], section: .visible, placement: .end)
        let outcome = await SettingsURIHandler.LauncherEnvironment.authorizedMove(move, gate: held.appState.menuBarManager.revealGate) { _ in
            ran = true
            return .refused(.moveRefused)
        }
        #expect(outcome == .refused(.layoutUnreadable(newer: false)) && !ran)
        #expect(LayoutBatchMoveError.layoutUnreadable(newer: true).details == HeldLayoutText.moveRefused(newer: true))
        #expect(held.script.asked == 0)
    }

    @Test("A group move refused while held names nothing")
    func groupRefusalNamesNothing() {
        let group = LayoutBarFeedbackCenter.blockedGroupMove(groupName: "Secret Ledger", section: .visible, refusal: .layoutUnreadable)
        #expect(!group.title.contains("Secret Ledger") && !group.message.contains("Secret Ledger"))
        #expect(group.title == HeldLayoutText.layoutRefusal.title)
    }

    // MARK: Folders (B6)

    @Test("Folder off and Add to change no folder, group, note or record, ask nothing, and say why")
    func folderEditsAreRefused() async throws {
        let held = try HeldLayoutWorld(savedOrder: ["hidden": [Self.c.uniqueIdentifier]])
        try held.lock()
        let a = HeldLayoutWorld.item("fa", "A"), b = HeldLayoutWorld.item("fb", "B")
        held.world.seat([a, b])
        held.world.seat([Self.c], in: .hidden)
        let id = try #require(held.appState.itemGroupManager.createGroup(name: "Folder", items: [a, b])).id
        held.folders.markFolder(id, true)
        let groups = held.appState.itemGroupManager.snapshot(), record = held.controller.record
        let notes = held.folders.priorSectionsEntry(for: id)
        var declined = 0

        held.folders.setFolder(false, for: .user(id), members: [], declined: { declined += 1 })
        #expect(held.appState.layoutFeedback.refusal?.title == HeldLayoutText.folderRefusal.title)
        held.appState.layoutFeedback.clear()
        var joined: Bool?
        held.folders.join([Self.c], into: id, manager: held.appState.itemGroupManager, actionName: "Add to Folder", undoManager: nil) { joined = $0 }
        await RevealLockFixture.yield { false }

        #expect(declined == 1 && joined == false)
        #expect(held.appState.layoutFeedback.refusal?.title == HeldLayoutText.folderRefusal.title)
        #expect(held.folders.isFolder(.user(id)))
        #expect(held.appState.itemGroupManager.snapshot() == groups)
        #expect(held.folders.priorSectionsEntry(for: id) == notes)
        #expect(held.controller.record == record && held.bytes == HeldLayoutWorld.broken)
        #expect(held.script.asked == 0)
    }

    @Test("Folder on changes no group or folder and says why")
    func folderOnIsRefused() async throws {
        let held = try HeldLayoutWorld()
        let a = HeldLayoutWorld.item("oa", "A"), b = HeldLayoutWorld.item("ob", "B")
        held.world.seat([a, b])
        let id = try #require(held.appState.itemGroupManager.createGroup(name: "Plain", items: [a, b])).id
        let groups = held.appState.itemGroupManager.snapshot()
        var declined = 0

        held.folders.setFolder(true, for: .user(id), members: [a, b], declined: { declined += 1 })
        await RevealLockFixture.yield { false }

        #expect(declined == 1 && !held.folders.isFolder(.user(id)))
        #expect(held.appState.itemGroupManager.snapshot() == groups)
        #expect(held.appState.layoutFeedback.refusal?.title == HeldLayoutText.folderRefusal.title)
    }

    // MARK: Tools and backups (B2, N7)

    @Test("Reset Layout is refused before its backup and before the swap stops")
    func resetIsRefusedFirst() async throws {
        let held = try HeldLayoutWorld()
        let requests = LayoutBackups.BackupRequests()
        let generation = held.appState.menuBarManager.swap.generation
        await LayoutBackups.$asked.withValue(requests) {
            await #expect(throws: LayoutBackups.RestoreError.layoutUnreadable) {
                try await held.appState.itemManager.resetLayoutToFreshState()
            }
        }
        #expect(requests.reasons.isEmpty)
        #expect(held.appState.menuBarManager.swap.generation == generation)
        #expect(LayoutBackups.RestoreError.layoutUnreadable.errorDescription == HeldLayoutText.toolsRefused)
    }

    @Test("Rebuild is refused before it reads the bar or backs anything up")
    func rebuildIsRefused() async throws {
        let held = try HeldLayoutWorld()
        let requests = LayoutBackups.BackupRequests()
        await LayoutBackups.$asked.withValue(requests) {
            await #expect(throws: LayoutBackups.RestoreError.layoutUnreadable) {
                try await LayoutBackups.rebuild(appState: held.appState, preflight: {}, places: { _ in [:] })
            }
        }
        #expect(requests.reasons.isEmpty)
    }

    @Test("No backup is taken while held, an import's included")
    func backupsAreSkipped() async throws {
        let held = try HeldLayoutWorld()
        let requests = LayoutBackups.BackupRequests()
        let outcome = await LayoutBackups.$asked.withValue(requests) {
            LayoutBackups.makeBefore(.beforeImport, appState: held.appState)
            return await LayoutBackups.makeBeforeWaiting(.beforeRestore, appState: held.appState, in: nil)
        }
        #expect(requests.reasons.isEmpty)
        #expect(outcome.recoverableURL == nil)
    }

    // MARK: Profiles (B3, S4)

    @Test("The keeper keeps nothing, and the page's layout update is refused before any capture")
    func profilesTakeNoLayout() async throws {
        let held = try HeldLayoutWorld()
        let directory = try ProfileTestDirectory.make(seeding: ["Work"])
        defer { try? FileManager.default.removeItem(at: directory) }
        let profiles = ProfileManager(profilesDirectory: directory)
        let id = try #require(profiles.profiles.first?.id)
        profiles.activeProfileID = id
        let before = try profiles.loadProfile(id: id).modifiedAt
        let keeper = ProfileLayoutKeeper(
            profileManager: profiles, itemManager: held.appState.itemManager,
            groupManager: MenuBarItemGroupManager(scratch: .empty), sleep: { _ in /* At once. */ }
        )

        keeper.noteUserLayoutChange()
        for _ in 0 ..< 20 {
            await Task.yield()
        }

        #expect(keeper.awaitingReadableBar == nil)
        #expect(try profiles.loadProfile(id: id).modifiedAt == before)
        let performer = ProfilePagePerformer(profileManager: profiles, appState: held.appState)
        #expect(throws: ProfileUpdateError.layoutUnreadable(newer: false)) { _ = try performer.perform(.update(id: id, scope: .layoutOnly)) }
        #expect(throws: ProfileUpdateError.layoutUnreadable(newer: false)) { _ = try performer.perform(.update(id: id, scope: .all)) }
        #expect(try profiles.loadProfile(id: id).modifiedAt == before)
    }

    @Test("Applying is refused at the preflight; only an apply the person asked for says so")
    func profileApplyRefusals() throws {
        let held = try HeldLayoutWorld()
        #expect(ProfileLayoutPreflight.refusal(in: held.appState) == .layoutUnreadable(newer: false))
        let key = ProfileApplyEpisode.Key(profileID: UUID(), source: .settle, conditionGeneration: UUID())
        func result(_ origin: ProfileApplyOrigin) -> ProfileApplyResult {
            ProfileApplyResult(
                attemptID: UUID(), profileID: key.profileID, origin: origin, settings: .untouched,
                layout: .refused(.layoutUnreadable(newer: false)), backupURL: nil
            )
        }
        #expect(result(.automatic(key)).notice == nil)
        #expect(result(.manual(.menu)).notice == HeldLayoutText.profileNotApplied(newer: false))
        #expect(!ProfileApplyEpisode.waitsForReadableSettle(result(.automatic(key))))
    }

    // MARK: The swap (B4)

    @Test("A swap is refused before the lock asks, and its commit saves no memory")
    func swapIsRefused() throws {
        let held = try HeldLayoutWorld()
        let manager = held.appState.menuBarManager
        var said: [String] = [], toggled = false
        let started = manager.requestSwap(appState: held.appState, toggle: { toggled = true; return true }, refuseHeld: { said.append($0) })
        #expect(!started)
        #expect(!toggled && said == [HeldLayoutText.swapRefused(newer: false)])

        let authorization = try #require(manager.revealGate.immediateSwapAuthorization())
        var env = SwapEnvironment.live(appState: held.appState, manager: manager, authorization: authorization)
        env.show = { _, text in said.append(text) }
        #expect(!manager.swap.mayCommit(env))
        #expect(said.last == HeldLayoutText.swapRefused(newer: false))
        #expect(SwapMemory.load() == nil && !manager.isSwapped)
    }

    // MARK: New items (S1, N4)

    @Test("A kept question's answer waits again with the held line, and its placement is blocked")
    func keptQuestionsWait() async throws {
        let held = try HeldLayoutWorld()
        #expect(ArrivalPlacement.blocker(held.appState, held.controller) == "the saved layout can't be read")
        let reason = await ArrivalTriage.assignLive([Self.c.uniqueIdentifier], to: .hidden, appState: held.appState)
        #expect(reason == HeldLayoutText.moveRefused(newer: false))
    }

    // MARK: Layout's own actions (S2)

    @Test("Forget Missing Items is refused and its notice stays; the merge waits for the layout")
    func forgetAndMergeWait() throws {
        let key = "com.example.u:Item-2"
        let held = try HeldLayoutWorld(savedOrder: ["hidden": [key]])
        for _ in 0 ..< UntitledKeyDrift.passes {
            held.controller.untitledDrift.note(["com.example.u": [key]])
        }
        #expect(held.controller.forgetMissingUntitledItems(of: "com.example.u").isEmpty)
        #expect(held.controller.untitledDrift.drifted["com.example.u"] == [key])
        #expect(held.controller.sectionAssignment[key] == .hidden)
        #expect(held.controller.standInMergeHold(StandInMergeEnvironment()) == "the saved layout can't be read")
    }

    // MARK: The HUD (S3, Q6)

    @Test("Only a person's drag shows the HUD, once a launch; a launch's read shows none")
    func hudOncePerLaunch() throws {
        let held = try HeldLayoutWorld(savedOrder: Self.hiddenOrder)
        var shown: [String] = []
        let moves: [(section: MenuBarSectionName, items: [MenuBarItem])] = [(.visible, [Self.c])]
        ObservedMembershipAdoption.commit(moves, reason: "test", afterUserDrag: false, appState: held.appState) { shown.append($0.message) }
        #expect(shown.isEmpty, "a launch's read shows none, and leaves the launch's one HUD for a drag")
        for _ in 0 ..< 2 {
            ObservedMembershipAdoption.commit(moves, reason: "test", afterUserDrag: true, appState: held.appState) { shown.append($0.message) }
        }
        #expect(shown == [HeldLayoutText.hud])
        #expect(held.controller.sectionAssignment[Self.c.canonicalIdentifier] == .hidden)
    }

    // MARK: Lists in the app (N6)

    @Test("In the app, an item the record in use doesn't assign is behind every lock while held")
    func unlistedItemsAreScreened() throws {
        let held = try HeldLayoutWorld(savedOrder: ["visible": [Self.c.uniqueIdentifier]])
        try held.lock()
        let gate = held.appState.menuBarManager.revealGate
        #expect(gate.isScreened("com.example.z:Z"))
        #expect(!gate.isScreened(Self.c.uniqueIdentifier))
    }

    // MARK: Copy (§4)

    @Test("A newer version's text names the newer version that saved it, and never points to Set Aside without its cost")
    func copyPointsTheWayOut() {
        let newer = [
            HeldLayoutText.moveRefused(newer: true), HeldLayoutText.swapRefused(newer: true), HeldLayoutText.swapRefused(newer: true, back: true),
            HeldLayoutText.profileNotApplied(newer: true), HeldLayoutText.profileNotSaved(newer: true), HeldLayoutText.message(newer: true),
            HeldLayoutText.tradeBackRefused(newer: true), HeldLayoutText.elsewhereNotice(newer: true),
        ]
        for text in newer {
            #expect(text.localizedCaseInsensitiveContains("a newer version of"), "says what saved it")
            #expect(!text.contains("that version"), "no version without its antecedent")
            #expect(!text.contains("aside") || text.contains("copy"), "Set Aside only with what it costs")
        }
        #expect(HeldLayoutText.moveRefused(newer: true).hasSuffix("open the newer version that saved it."))
        #expect(HeldLayoutText.moveRefused(newer: false).hasSuffix("Open Layout to see why."))
        #expect(HeldLayoutText.swapRefused(newer: false, back: true).hasSuffix("set the saved layout aside in Layout."))
        #expect(!HeldLayoutText.confirmation(newer: false).contains("newer version"))
        #expect(HeldLayoutText.confirmation(newer: false).contains("apply that profile afterwards"))
        #expect(HeldLayoutText.pill(newer: true) != HeldLayoutText.pill(newer: false))
        #expect(!HeldLayoutText.confirmationTitle.contains("'"), "the catalog's apostrophe")
        #expect(!HeldLayoutText.folderRefusal.title.hasSuffix("."), "a title, not a sentence")
        #expect(!UnreadableLayoutDataNotice.message(groupsUnreadable: false, newer: false).contains("layout"), "#460's notice is its own")
    }
}
