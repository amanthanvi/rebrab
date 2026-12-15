//
//  LayoutBackupsPreimageTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import Testing
@testable import Thaw

/// Restore's and Rebuild's preimage (wringer 03#6): neither changes the swap, the pins, the undo history or the section
/// record until a verified backup of the layout it replaces is saved with its lease, or that layout is genuinely empty;
/// and, once it holds the lane, only while the layout is still the one backed up.
@MainActor
@Suite("Restore and Rebuild preimage", .serialized, .scratchDefaults, .barReadable)
struct LayoutBackupsPreimageTests {
    enum Repair: String, CaseIterable, Sendable {
        case restore, rebuild

        var reason: LayoutBackup.Reason {
            self == .restore ? .beforeRestore : .beforeRebuild
        }
    }

    /// A swapped bar: A (Visible before) in Hidden, W and V (Hidden before) in Visible, with its memory saved and the
    /// swap on; a pinned app, an undo step, and a folder holding one backup to restore. Live: on the real section
    /// controller, whose record is saved in defaults of its own; otherwise on a recording one.
    @MainActor
    final class World {
        static let a = "com.example.a:A", w = "com.example.w:W", v = "com.example.v:V"
        static let pins: Set<String> = ["com.example.pinned"]

        let appState = AppState()
        /// The watches this world's Restores and Rebuilds start (run sets it as the task's registry).
        let watches = LayoutBackups.PreimageWatchRegistry()
        let folder: URL
        let target: URL
        let recording: RecordingSectionController?
        let live: RebrabSectionController?
        private let defaults: UserDefaults?
        private let suiteName: String

        static func memory() -> SwapMemory {
            var memory = SwapMemory(
                sectionsBefore: [a: "visible", w: "hidden", v: "hidden"],
                sectionsSwapped: [a: "hidden", w: "visible", v: "visible"],
                orderBefore: ["visible": [a], "hidden": [w, v]]
            )
            memory.phase = .swapped
            return memory
        }

        init(live isLive: Bool = false) throws {
            let name = "LayoutBackupsPreimageTests-\(UUID().uuidString)"
            suiteName = name
            let folder = FileManager.default.temporaryDirectory.appending(path: name, directoryHint: .isDirectory)
            self.folder = folder
            let restored = LayoutBackups.backup(
                itemSectionMap: [:], itemOrder: ["visible": [World.a], "hidden": [World.w, World.v]], pinnedHidden: [], pinnedAlwaysHidden: [],
                table: nil, reason: .beforeProfileApply, build: "test", now: Date(timeIntervalSince1970: 1_800_000_000)
            )
            target = try #require(try LayoutBackups.save(restored, in: folder))
            let map = [World.w: "visible", World.v: "visible", World.a: "hidden"]
            if isLive {
                let defaults = try #require(UserDefaults(suiteName: name))
                defaults.removePersistentDomain(forName: name)
                self.defaults = defaults
                let controller = RebrabSectionController(context: nil, hider: ListingHider(), defaults: defaults, ownBundleIDs: [])
                ExplicitLayoutEdit.perform {
                    controller.applyProfileLayout(itemSectionMap: map, itemOrder: ["visible": [World.w, World.v], "hidden": [World.a]])
                }
                live = controller
                recording = nil
                appState.menuBarManager.sectionController = controller
                appState.itemManager.appState = appState
            } else {
                defaults = nil
                live = nil
                let controller = RecordingSectionController(order: [.visible: [World.w, World.v], .hidden: [World.a]])
                controller.sectionAssignment = map.compactMapValues(MenuBarSectionName.init(rawValue:))
                recording = controller
                appState.menuBarManager.sectionController = controller
            }
            World.memory().save()
            appState.menuBarManager.swap.isSwapped = true
            appState.itemManager.pinnedHiddenBundleIDs = World.pins
            let undo = appState.layoutUndo
            undo.beginUndoGrouping()
            undo.registerUndo(withTarget: appState) { _ in }
            undo.endUndoGrouping()
        }

        /// A second live controller on the same saved record, as a restarted engine would be.
        func replacementController() -> RebrabSectionController? {
            defaults.map { RebrabSectionController(context: nil, hider: ListingHider(), defaults: $0, ownBundleIDs: []) }
        }

        /// The live controller's saved record; nil on a recording one.
        func savedRecord() -> SectionLayoutRecord? {
            defaults.flatMap { SectionLayoutRecord.load(from: $0) }
        }

        func remove() {
            try? FileManager.default.removeItem(at: folder)
            defaults?.removePersistentDomain(forName: suiteName)
        }
    }

    /// Runs repair on world's bar, which reads as readable unless places says otherwise, with lane refusing any apply
    /// that reaches it (nil: the apply runs), and returns the RestoreError it threw (nil: it returned). Seeded: each
    /// backup it asks for is saved from requests' seed (testPreimage() unless the test seeded its own); otherwise from a
    /// capture, which in a test host lists no items. preflight is the check it runs at the request and again in the lane.
    func run(
        _ repair: Repair,
        _ world: World,
        seeded: Bool = true,
        hostFolder: Bool = false,
        folder: URL? = nil,
        preflight: @escaping () throws -> Void = {},
        places: @escaping LayoutBackups.Places = { _ in [:] },
        requests: LayoutBackups.BackupRequests,
        lane: LayoutApplyReport.LaneRefusal?
    ) async -> LayoutBackups.RestoreError? {
        let saveFolder: URL? = hostFolder ? nil : folder ?? world.folder
        let body = { () async throws -> LayoutBackups.Outcome in
            if repair == .restore {
                return try await LayoutBackups.restore(world.target, appState: world.appState, folder: world.folder, preflight: preflight, places: places)
            }
            return try await LayoutBackups.rebuild(appState: world.appState, folder: saveFolder, preflight: preflight, places: places)
        }
        return await LayoutBackups.PreimageWatch.$registry.withValue(world.watches) {
            await LayoutApplyReport.$laneRefusal.withValue(lane) {
                do {
                    if seeded {
                        _ = try await LayoutBackups.withTestPreimage(requests, body)
                    } else {
                        _ = try await LayoutBackups.$asked.withValue(requests) { try await body() }
                    }
                    return nil
                } catch {
                    return error as? LayoutBackups.RestoreError
                }
            }
        }
    }

    private func files(in folder: URL) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
    }

    func isBarUnreadable(_ error: LayoutBackups.RestoreError?) -> Bool {
        if case .barUnreadable = error { return true }
        return false
    }

    /// The swap traded back and cleared, with A back in Visible on the live controller's saved record.
    func expectTradedBack(_ world: World, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(!world.appState.menuBarManager.isSwapped && SwapMemory.load() == nil, "the swap was traded back", sourceLocation: sourceLocation)
        #expect(world.savedRecord()?.assignment[World.a] == .visible, sourceLocation: sourceLocation)
    }

    /// Counts the bar reads a repair asks for (places), answering readable up to readable of them, then unreadable.
    @MainActor
    final class BarReads {
        private(set) var count = 0
        private let readable: Int

        init(readable: Int) {
            self.readable = readable
        }

        func places(_: [MenuBarItem]) -> [String: LayoutBackups.BarPlace]? {
            count += 1
            return count <= readable ? [:] : nil
        }
    }

    /// Counts a repair's preflight checks, running inLane before the second: the one in its turn of the lane.
    @MainActor
    final class Preflight {
        private(set) var calls = 0
        private let inLane: @MainActor () throws -> Void

        init(inLane: @escaping @MainActor () throws -> Void) {
            self.inLane = inLane
        }

        func check() throws {
            calls += 1
            if calls == 2 { try inLane() }
        }
    }

    /// Nothing changed on world: no commit (record is what the live controller's saved record should be), the swap and
    /// its memory kept, the pins as given, the undo step kept, nothing armed, no watch left and the lane free.
    func expectNothingChanged(
        _ world: World, pins: Set<String> = World.pins, record: SectionLayoutRecord? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let manager = world.appState.itemManager
        if let recording = world.recording {
            #expect(recording.commitScopes.isEmpty, "nothing committed", sourceLocation: sourceLocation)
        }
        if world.live != nil {
            #expect(world.savedRecord() == record, "the saved record is as it was", sourceLocation: sourceLocation)
        }
        #expect(world.appState.menuBarManager.isSwapped && SwapMemory.load() == World.memory(), "the swap is kept", sourceLocation: sourceLocation)
        #expect(manager.pinnedHiddenBundleIDs == pins, sourceLocation: sourceLocation)
        #expect(world.appState.layoutUndo.canUndo, "the undo history is kept", sourceLocation: sourceLocation)
        #expect(manager.activeProfileLayout == nil && !manager.isApplyingProfileLayout, "nothing armed", sourceLocation: sourceLocation)
        #expect(world.watches.subscribed == 0, "no watch left subscribed", sourceLocation: sourceLocation)
        #expect(manager.repairs.isLaneIdle, sourceLocation: sourceLocation)
    }

    /// A valid layout too large to save (over maxFileSize), so the backup's save fails.
    private static func oversized() -> LayoutBackup {
        let long = String(repeating: "x", count: 6000)
        let items = (0 ..< 400).map { "com.example.big\($0):\(long)" }
        return LayoutBackups.backup(
            itemSectionMap: [:], itemOrder: ["visible": items], pinnedHidden: [], pinnedAlwaysHidden: [],
            table: nil, reason: .beforeRestore, build: "test"
        )
    }

    // MARK: The backup comes first

    @Test("A backup that can't be saved refuses Restore and Rebuild before the swap is traded back or anything changes", arguments: Repair.allCases)
    func failedBackupBlocksRestoreAndRebuildBeforeSwapTradeBack(repair: Repair) async throws {
        let world = try World()
        defer { world.remove() }
        let requests = LayoutBackups.BackupRequests()
        requests.seed = Self.oversized()
        let lane = LayoutApplyReport.LaneRefusal()
        let result = await run(repair, world, requests: requests, lane: lane)
        #expect(result == .backupTooLarge, "said for what it is: a retry can't help")
        #expect(requests.reasons == [repair.reason])
        #expect(files(in: world.folder) == [world.target.lastPathComponent], "no backup saved, none pruned")
        #expect(lane.sources.isEmpty, "no apply reached the lane")
        expectNothingChanged(world)
        let text = LayoutBackups.RestoreError.backupTooLarge.errorDescription ?? ""
        #expect(text.contains("too large") && text.contains("changed nothing") && text.contains("Reset Layout…"))
        let retry = LayoutBackups.RestoreError.backupFailed.errorDescription ?? ""
        #expect(retry.contains("changed nothing") && retry.contains("Try again"))
    }

    @Test("A Rebuild whose backups folder can't be written refuses, changing nothing, and says so")
    func unwritableBackupFolderRefusesRebuild() async throws {
        let world = try World()
        defer { world.remove() }
        // A file where the backups folder should be.
        let blocked = world.folder.appending(path: "blocked")
        #expect(FileManager.default.createFile(atPath: blocked.path, contents: Data()))
        let requests = LayoutBackups.BackupRequests()
        let lane = LayoutApplyReport.LaneRefusal()
        let result = await run(.rebuild, world, folder: blocked, requests: requests, lane: lane)
        #expect(result == .backupFolderUnwritable)
        #expect(lane.sources.isEmpty)
        expectNothingChanged(world)
        let text = LayoutBackups.RestoreError.backupFolderUnwritable.errorDescription ?? ""
        #expect(text.contains("LayoutBackups folder") && text.contains("changed nothing"))
    }

    @Test("A layout no backup may hold refuses Restore and Rebuild, changing nothing, and says to use Reset Layout…", arguments: Repair.allCases)
    func nonEmptyInvalidLayoutIsRefusedWithLockoutGuidance(repair: Repair) async throws {
        let world = try World()
        defer { world.remove() }
        let requests = LayoutBackups.BackupRequests()
        // The Clock in Hidden: a protected item in a concealed section, which validate refuses.
        requests.seed = LayoutBackups.testPreimage(["visible": [World.a], "hidden": ["com.apple.MenuBarAgent:com.apple.menuextra.clock"]])
        let lane = LayoutApplyReport.LaneRefusal()
        let result = await run(repair, world, requests: requests, lane: lane)
        #expect(result == .backupInvalid)
        #expect(files(in: world.folder) == [world.target.lastPathComponent])
        #expect(lane.sources.isEmpty)
        expectNothingChanged(world)
        let text = LayoutBackups.RestoreError.backupInvalid.errorDescription ?? ""
        #expect(text.contains("Reset Layout…") && text.contains("changed nothing"))
    }

    /// What a test's app has besides a backup that finds nothing.
    enum Content: String, CaseIterable, Sendable {
        case nothing, order, assignment, pinnedHidden, pinnedAlwaysHidden, savedSwap
    }

    @Test("A backup that finds nothing admits a Restore only when there's no layout to lose: no section, order, pin or saved swap", arguments: Content.allCases)
    func genuinelyEmptyLayoutAllowsRepairRestore(content: Content) async throws {
        let world = try World()
        defer { world.remove() }
        // An empty app: no swap, no pin, no record, but for content.
        SwapMemory.clear()
        world.appState.menuBarManager.swap.isSwapped = false
        world.appState.itemManager.pinnedHiddenBundleIDs = []
        let controller = RecordingSectionController()
        world.appState.menuBarManager.sectionController = controller
        switch content {
        case .nothing: break
        case .order: controller.sectionItemOrder = [.visible: [World.a]]
        case .assignment: controller.sectionAssignment = [World.a: .visible]
        case .pinnedHidden: world.appState.itemManager.pinnedHiddenBundleIDs = ["com.example.pinned"]
        case .pinnedAlwaysHidden: world.appState.itemManager.pinnedAlwaysHiddenBundleIDs = ["com.example.pinned"]
        case .savedSwap:
            // Its memory holds the layout from before the swap.
            World.memory().save()
            world.appState.menuBarManager.swap.isSwapped = true
        }
        let requests = LayoutBackups.BackupRequests()
        let lane = LayoutApplyReport.LaneRefusal()
        let result = await run(.restore, world, seeded: false, requests: requests, lane: lane)
        if content == .nothing {
            #expect(result == .cancelled && lane.sources == [.backupRestore], "it went on to the apply")
        } else {
            #expect(result == .backupFailed && lane.sources.isEmpty, "a capture that found nothing isn't proof the layout is empty")
            #expect(controller.commitScopes.isEmpty)
        }
        if content == .savedSwap {
            #expect(world.appState.menuBarManager.isSwapped && SwapMemory.load() == World.memory(), "the swap is kept")
        }
        #expect(requests.reasons == [.beforeRestore])
        #expect(files(in: world.folder) == [world.target.lastPathComponent], "an empty capture saves no file")
        #expect(world.watches.subscribed == 0)
    }

    @Test("A backup that finds nothing never admits a Rebuild: it has a saved record or a saved swap to lose", arguments: [Content.order, .savedSwap])
    func emptyCaptureRefusesRebuild(content: Content) async throws {
        let world = try World()
        defer { world.remove() }
        SwapMemory.clear()
        world.appState.menuBarManager.swap.isSwapped = false
        world.appState.itemManager.pinnedHiddenBundleIDs = []
        let controller = RecordingSectionController()
        world.appState.menuBarManager.sectionController = controller
        if content == .order {
            // A saved record Rebuild would write: an order, with its item assigned.
            controller.sectionItemOrder = [.visible: [World.a]]
            controller.sectionAssignment = [World.a: .visible]
        } else {
            World.memory().save()
            world.appState.menuBarManager.swap.isSwapped = true
        }
        let requests = LayoutBackups.BackupRequests()
        let lane = LayoutApplyReport.LaneRefusal()
        let result = await run(.rebuild, world, seeded: false, requests: requests, lane: lane)
        #expect(result == .backupFailed, "a capture that found nothing isn't proof the layout is empty")
        #expect(requests.reasons == [.beforeRebuild])
        #expect(lane.sources.isEmpty && controller.commitScopes.isEmpty, "nothing reached the lane or committed")
        if content == .savedSwap {
            #expect(world.appState.menuBarManager.isSwapped && SwapMemory.load() == World.memory(), "the swap is kept")
        }
        #expect(world.watches.subscribed == 0)
    }

    @Test("A hosted Rebuild given no folder saves no backup, so it refuses having changed nothing")
    func skippedBackupRefusesRebuild() async throws {
        try #require(TestHosting.isActive(environment: ProcessInfo.processInfo.environment), "this test runs hosted")
        let world = try World()
        defer { world.remove() }
        let requests = LayoutBackups.BackupRequests()
        let lane = LayoutApplyReport.LaneRefusal()
        let result = await run(.rebuild, world, hostFolder: true, requests: requests, lane: lane)
        #expect(result == .backupFailed)
        #expect(requests.reasons == [.beforeRebuild])
        #expect(lane.sources.isEmpty)
        expectNothingChanged(world)
    }

    @Test("A backup taken while Accessibility can't read the bar refuses Restore and Rebuild as an unreadable bar does", arguments: Repair.allCases)
    func accessUnavailableRefuses(repair: Repair) async throws {
        let world = try World()
        defer { world.remove() }
        let requests = LayoutBackups.BackupRequests()
        let lane = LayoutApplyReport.LaneRefusal()
        let result = await BarReadGate.$override.withValue(.init(trusted: false, steady: true)) {
            await run(repair, world, seeded: false, requests: requests, lane: lane)
        }
        #expect(isBarUnreadable(result))
        #expect(requests.reasons == [repair.reason])
        #expect(files(in: world.folder) == [world.target.lastPathComponent])
        #expect(lane.sources.isEmpty)
        expectNothingChanged(world)
    }

    // MARK: The layout backed up is the one replaced

    /// What changes between the backup and the lane: the layout, or the bar starts settling, or a ⌘-drag's membership
    /// reading is scheduled.
    enum Trigger: String, CaseIterable, Sendable {
        case none, controllerReplaced, controllerAgain, committed, pins, display, settling, membershipPending
    }

    @Test(
        "Restore and Rebuild refuse, having changed nothing, if the layout changed between their backup and their turn of the lane; unchanged, they go on",
        arguments: Repair.allCases, Trigger.allCases
    )
    func interveningEditBetweenCaptureAndLaneRefusesStalePreimage(repair: Repair, trigger: Trigger) async throws {
        let world = try World(live: true)
        defer { world.remove() }
        world.appState.profileManager.place = { (nil, "display-1") }
        let manager = world.appState.itemManager
        let repairs = manager.repairs
        let hold = try #require(await repairs.enter(.profileLayoutApply, priority: .user))
        let requests = LayoutBackups.BackupRequests()
        let lane = LayoutApplyReport.LaneRefusal()
        let change = Task { await self.run(repair, world, requests: requests, lane: lane) }
        defer {
            manager.barSettling.releaseForTesting()
            manager.manualMembershipTask?.cancel()
            manager.manualMembershipTask = nil
        }
        // Its backup saved, the change waits for the lane; the layout changes now.
        let waiting = await eventually { repairs.userWorkIsWaiting }
        #expect(waiting)
        #expect(world.watches.subscribed == 1)
        var pins = World.pins
        switch trigger {
        case .none:
            break
        case .controllerReplaced:
            world.appState.menuBarManager.sectionController = try #require(world.replacementController())
        case .controllerAgain:
            // Another controller, then the first again (#488): the stand-in for a later controller at a freed one's address.
            let first = world.appState.menuBarManager.sectionController
            world.appState.menuBarManager.sectionController = try #require(world.replacementController())
            world.appState.menuBarManager.sectionController = first
        case .committed:
            // A routine mirror of the bar's order (adoptMirroredOrder) commits and announces it.
            #expect(world.live?.adoptObservedOrder([.visible: [World.v, World.w]]) == true)
        case .pins:
            pins.insert("com.example.newer")
            world.appState.itemManager.pinnedHiddenBundleIDs = pins
        case .display:
            world.appState.profileManager.place = { (nil, "display-2") }
        case .settling:
            manager.barSettling.holdForTesting()
        case .membershipPending:
            manager.manualMembershipTask = Task { try? await Task.sleep(for: .seconds(3600)) }
        }
        let record = world.savedRecord()
        repairs.leave(hold)
        let result = await change.value
        #expect(requests.reasons == [repair.reason])
        guard trigger == .none else {
            #expect(result == .layoutChangedBeforeApply)
            #expect(lane.sources.isEmpty, "no apply reached the lane")
            expectNothingChanged(world, pins: pins, record: record)
            if trigger == .settling {
                #expect(manager.barSettling.isSettling, "it refused at once, holding the lane through no settle")
            }
            let text = LayoutBackups.RestoreError.layoutChangedBeforeApply.errorDescription ?? ""
            #expect(text.contains("didn’t apply the layout") && text.contains("Try again") && !text.contains("nothing was changed"))
            return
        }
        #expect(world.watches.subscribed == 0)
        switch repair {
        case .restore:
            #expect(result == .cancelled, "it went on to the apply, which the test refuses")
            #expect(lane.sources == [.backupRestore])
            #expect(world.appState.menuBarManager.isSwapped && SwapMemory.load() == World.memory())
        case .rebuild:
            // Traded back in Rebuild's own turn of the lane, which it neither queued for again nor had taken over, then
            // on to the apply, which the test refuses.
            #expect(result == .tradedBack(then: .cancelled))
            #expect(lane.sources == [.rebuildSavedLayout])
            expectTradedBack(world)
            #expect(repairs.lane.takeovers == 0, "the trade back didn't wait for the lane Rebuild holds")
        }
    }

    // MARK: Waited for before the backup

    /// What keeps the bar busy as Restore or Rebuild is pressed.
    enum Busy: String, CaseIterable, Sendable {
        case settling, reading
    }

    /// Ends a busy bar the way its own end would: commits an order first, then lets the settle or the reading go.
    @MainActor
    private final class BusyBar {
        private(set) var sawBackup: Bool?
        private(set) var readingDone = false

        /// Starts a ⌘-drag's membership reading on manager that runs until end lets it go.
        func scheduleReading(on manager: MenuBarItemManager) {
            manager.manualMembershipTask = Task {
                while !self.readingDone {
                    try? await Task.sleep(for: .milliseconds(10))
                }
                manager.manualMembershipTask = nil
            }
        }

        /// Waits until requests names a backup, or about 1 s at most, noting which; then commits an order on world's live
        /// controller and ends the settle or the reading.
        func end(_ busy: Busy, world: World, requests: LayoutBackups.BackupRequests) async {
            let deadline = ContinuousClock.now + .seconds(1)
            while requests.reasons.isEmpty, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(10))
            }
            sawBackup = !requests.reasons.isEmpty
            #expect(world.live?.adoptObservedOrder([.visible: [World.v, World.w]]) == true)
            switch busy {
            case .settling: world.appState.itemManager.barSettling.releaseForTesting()
            case .reading: readingDone = true
            }
        }
    }

    @Test(
        "Restore and Rebuild let a settle or a ⌘-drag's membership reading finish before they back the layout up, so what those commit isn't a change",
        arguments: Repair.allCases, Busy.allCases
    )
    func busyBarIsWaitedForBeforeTheBackup(repair: Repair, busy: Busy) async throws {
        let world = try World(live: true)
        defer { world.remove() }
        let manager = world.appState.itemManager
        let bar = BusyBar()
        switch busy {
        case .settling: manager.barSettling.holdForTesting()
        case .reading: bar.scheduleReading(on: manager)
        }
        defer {
            manager.barSettling.releaseForTesting()
            manager.manualMembershipTask?.cancel()
            manager.manualMembershipTask = nil
        }
        let requests = LayoutBackups.BackupRequests()
        let lane = LayoutApplyReport.LaneRefusal()
        let ending = Task { await bar.end(busy, world: world, requests: requests) }
        let result = await run(repair, world, requests: requests, lane: lane)
        await ending.value
        // Judged by state: had the backup come first, the commit would have followed the watch's start and refused.
        #expect(bar.sawBackup == false, "no backup was asked for while the bar was busy")
        #expect(requests.reasons == [repair.reason])
        switch repair {
        case .restore:
            #expect(result == .cancelled, "it went on to the apply, which the test refuses")
            #expect(lane.sources == [.backupRestore])
        case .rebuild:
            #expect(result == .tradedBack(then: .cancelled), "it traded back and went on to the apply, which the test refuses")
            #expect(lane.sources == [.rebuildSavedLayout])
        }
        #expect(world.watches.subscribed == 0)
    }

    // MARK: Checked again in the lane

    @Test("Restore and Rebuild check their preflight again in their turn of the lane and refuse there, changing nothing", arguments: Repair.allCases)
    func preflightCheckedAgainInTheLane(repair: Repair) async throws {
        let world = try World(live: true)
        defer { world.remove() }
        let record = world.savedRecord()
        let preflight = Preflight(inLane: { throw LayoutBackups.RestoreError.noTableGrant })
        let lane = LayoutApplyReport.LaneRefusal()
        let result = await run(repair, world, preflight: { try preflight.check() }, requests: LayoutBackups.BackupRequests(), lane: lane)
        #expect(result == .noTableGrant)
        #expect(preflight.calls == 2, "once at the request, once in the lane")
        #expect(lane.sources.isEmpty)
        expectNothingChanged(world, record: record)
    }

    @Test("Restore and Rebuild read the bar again in their turn of the lane and refuse an unreadable one, the swap kept", arguments: Repair.allCases)
    func barReadAgainInTheLane(repair: Repair) async throws {
        let world = try World(live: true)
        defer { world.remove() }
        let record = world.savedRecord()
        // Readable at the request; unreadable from the lane on (a seeded backup reads no places).
        let reads = BarReads(readable: 1)
        let lane = LayoutApplyReport.LaneRefusal()
        let result = await run(repair, world, places: reads.places, requests: LayoutBackups.BackupRequests(), lane: lane)
        #expect(isBarUnreadable(result))
        #expect(reads.count == 2)
        #expect(lane.sources.isEmpty)
        expectNothingChanged(world, record: record)
    }

    @Test("Rebuild's apply reads the bar in its turn of the lane: unreadable there, it arms and writes nothing, and says the swap went back")
    func rebuildApplyReadsTheBarInTheLane() async throws {
        let world = try World(live: true)
        defer { world.remove() }
        let manager = world.appState.itemManager
        // Readable at the request and at the lane's own check; unreadable at the apply's read.
        let reads = BarReads(readable: 2)
        let result = await run(.rebuild, world, places: reads.places, requests: LayoutBackups.BackupRequests(), lane: nil)
        guard case let .tradedBack(then: reason) = result else {
            Issue.record("expected a refusal after the trade back, got \(String(describing: result))")
            return
        }
        #expect(isBarUnreadable(reason))
        #expect(reads.count == 3)
        expectTradedBack(world)
        #expect(manager.activeProfileLayout == nil && !manager.isApplyingProfileLayout, "nothing armed")
        #expect(world.watches.subscribed == 0)
        #expect(manager.repairs.isLaneIdle)
        let text = result?.errorDescription ?? ""
        #expect(text.contains("put the swapped sections back") && !text.contains("Nothing was changed"))
    }

    @Test("A settle that starts during Rebuild's trade back stops it after the trade back, saying the swap went back")
    func settleDuringTradeBackStopsRebuild() async throws {
        let world = try World(live: true)
        defer { world.remove() }
        let manager = world.appState.itemManager
        defer { manager.barSettling.releaseForTesting() }
        // In the lane, past its settle check: the settle starts as the trade back is about to run.
        let preflight = Preflight(inLane: { manager.barSettling.holdForTesting() })
        let lane = LayoutApplyReport.LaneRefusal()
        let result = await run(.rebuild, world, preflight: { try preflight.check() }, requests: LayoutBackups.BackupRequests(), lane: lane)
        #expect(result == .tradedBack(then: .layoutChangedBeforeApply))
        #expect(lane.sources.isEmpty, "no apply reached the lane")
        expectTradedBack(world)
        #expect(manager.barSettling.isSettling, "it didn't wait for the settle in the lane")
        #expect(manager.repairs.isLaneIdle && world.watches.subscribed == 0)
        let text = result?.errorDescription ?? ""
        #expect(text.contains("put the swapped sections back") && text.contains("Try again") && !text.contains("nothing was changed"))
    }

    /// A ⌘-drag's membership reading whose cache pass moves an item, so it needs the lane, as it can under a controller
    /// other than Rebrab's.
    @MainActor
    private final class Reading {
        private(set) var tookTheLane = false

        func schedule(on manager: MenuBarItemManager) {
            manager.manualMembershipTask = Task { await self.read(manager) }
        }

        private func read(_ manager: MenuBarItemManager) async {
            let move = try? await manager.repairs.beginMove()
            guard let move else { return }
            tookTheLane = true
            manager.repairs.endMove(move)
            manager.manualMembershipTask = nil
        }
    }

    @Test("A ⌘-drag's membership reading scheduled during Rebuild's trade back isn't waited for in the lane: Rebuild stops after the trade back")
    func membershipReadingDuringTradeBackStopsRebuild() async throws {
        let world = try World(live: true)
        defer { world.remove() }
        let manager = world.appState.itemManager
        let repairs = manager.repairs
        let reading = Reading()
        // Scheduled in the lane, past the admission check. Awaited in Rebuild's turn, it would wait for that turn, which only
        // a stale takeover would end.
        let preflight = Preflight(inLane: { reading.schedule(on: manager) })
        defer {
            manager.manualMembershipTask?.cancel()
            manager.manualMembershipTask = nil
        }
        let lane = LayoutApplyReport.LaneRefusal()
        let result = await run(.rebuild, world, preflight: { try preflight.check() }, requests: LayoutBackups.BackupRequests(), lane: lane)
        #expect(result == .tradedBack(then: .layoutChangedBeforeApply))
        #expect(lane.sources.isEmpty, "no apply reached the lane")
        expectTradedBack(world)
        let tookTheLane = await eventually { reading.tookTheLane }
        #expect(tookTheLane, "the reading got the lane once Rebuild gave it back")
        #expect(repairs.lane.takeovers == 0, "the trade back didn't wait for the reading, so nothing took Rebuild's turn over")
        #expect(world.watches.subscribed == 0)
    }

    // MARK: One turn of the lane

    @MainActor
    private final class Done {
        var value = false
    }

    @Test("An apply given its caller's turn of the lane runs in it, neither waiting for another nor for a settle, nor giving it back")
    func applyRunsInTheCallersHold() async throws {
        // AppState() leaves the item manager unattached, so the apply stops once it has armed what it was given.
        let appState = AppState()
        let manager = appState.itemManager
        let repairs = manager.repairs
        let hold = try #require(await repairs.enter(.profileLayoutApply, priority: .user))
        // A settle's end can apply the profile, which would wait for the lane the caller holds.
        manager.barSettling.holdForTesting()
        defer { manager.barSettling.releaseForTesting() }
        let done = Done()
        let apply = Task {
            let ran = await manager.applyProfileLayout(
                pinnedHidden: [], pinnedAlwaysHidden: [], sectionOrder: [:], itemSectionMap: [:],
                itemOrder: ["visible": [World.a]], existingHold: hold
            )
            done.value = true
            return ran
        }
        let settled = await eventually { done.value || repairs.userWorkIsWaiting }
        #expect(settled)
        #expect(!repairs.userWorkIsWaiting, "it didn't wait for the lane its caller holds")
        #expect(done.value, "it didn't wait for the settle")
        #expect(manager.barSettling.isSettling)
        #expect(!repairs.isLaneIdle, "the caller still holds the lane")
        manager.barSettling.releaseForTesting()
        repairs.leave(hold)
        _ = await apply.value
        #expect(repairs.isLaneIdle)
        withExtendedLifetime(appState) {}
    }

    @Test("The trade back's environment given its caller's turn of the lane enters no lane of its own and leaves that turn held")
    func heldSwapEnvironmentEntersNoLane() async throws {
        let world = try World(live: true)
        defer { world.remove() }
        let repairs = world.appState.itemManager.repairs
        let hold = try #require(await repairs.enter(.profileLayoutApply, priority: .user))
        let env = SwapEnvironment.live(appState: world.appState, manager: world.appState.menuBarManager, forRecovery: true, holding: hold)
        let done = Done()
        let entering = Task {
            let leave = await env.enterLane()
            done.value = true
            return leave
        }
        let settled = await eventually { done.value || repairs.userWorkIsWaiting }
        #expect(settled)
        #expect(!repairs.userWorkIsWaiting, "it didn't queue for the lane its caller holds")
        let leave = try #require(await entering.value)
        leave()
        #expect(!repairs.isLaneIdle, "its leave gives back nothing: the turn is the caller's")
        #expect(repairs.lane.takeovers == 0)
        repairs.leave(hold)
        #expect(repairs.isLaneIdle)
    }
}
