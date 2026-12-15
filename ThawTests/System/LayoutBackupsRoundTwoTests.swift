//
//  LayoutBackupsRoundTwoTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import Testing
@testable import Thaw

/// Council round 2 on #33: Rebuild and Restore decide what is on the bar from MenuBarAgent's own bar read, a restore
/// never prunes the backup it restores, and each change asks for its backup.
@MainActor
@Suite(.serialized, .scratchDefaults, .barReadable)
struct LayoutBackupsRoundTwoTests {
    /// Where the bar read places items, changed by a test between asking and evaluating.
    @MainActor
    final class PlaceBox {
        var place = LayoutBackups.BarPlace.hidden
    }

    // MARK: Production-shaped bar

    /// An app's item as the walk and the cache list it (no chevron among them: the walk skips it).
    private func item(_ app: String, _ title: String, x: CGFloat, pid: Int32, onScreen: Bool = true) -> MenuBarItem {
        MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.\(app)"), title: title, instanceIndex: 0),
            windowID: CGWindowID(abs(x) * 10 + 3), ownerPID: 100, sourcePID: pid,
            bounds: CGRect(x: x, y: 0, width: 24, height: 24), title: title, isOnScreen: onScreen
        )
    }

    private func drawn(_ app: String, _ label: String, x: CGFloat, pid: Int32, child: Int) -> DrawnItem {
        DrawnItem(
            kind: .statusItem, frame: CGRect(x: x, y: 0, width: 24, height: 24), ownerPID: pid,
            bundleID: "com.example.\(app)", bundlePath: "/Applications/\(app).app", executableName: app, label: label, childIndex: child
        )
    }

    /// The bar: macOS's chevron at 1000-1018, O (one item, collapsed left of it at 900), then D, E and F drawn at
    /// 1200, 1230 and 1260, and the Clock.
    private func bar() -> (snapshot: MenuBarSnapshot, table: PositionTable) {
        let snapshot = MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [
            drawn("o", "O", x: 900, pid: 21, child: 0),
            DrawnItem(kind: .overflowIndicator, frame: CGRect(x: 1000, y: 0, width: 18, height: 24), ownerPID: 1,
                      identifier: ItemResolver.overflowIndicatorIdentifier, childIndex: 1),
            drawn("d", "D", x: 1200, pid: 22, child: 2),
            drawn("e", "E", x: 1230, pid: 23, child: 3),
            drawn("f", "F", x: 1260, pid: 24, child: 4),
            DrawnItem(kind: .systemItem, frame: CGRect(x: 1400, y: 0, width: 200, height: 24), ownerPID: 1,
                      identifier: "com.apple.menuextra.clock", childIndex: 5),
        ])
        let positions: [String: Int] = ["status:com.example.o::O": 700, "status:com.example.d::D": 376, "status:com.example.e::E": 346,
                                        "status:com.example.f::F": 316, "module:Clock": 0]
        return (snapshot, MechanismPositionStore.table(keys: Array(positions.keys), positions: positions))
    }

    private func key(_ item: MenuBarItem) -> ItemKey? {
        ItemKey("status:\(item.tag.namespace)::\(item.tag.title)")
    }

    /// Round 2, 1: the chevron was looked for among the items, where it never is, so nothing counted as overflowed
    /// and an overflowed single-item app was named and written.
    @Test("Rebuild names items the bar read places out of the record's order and stuck ones, never an overflowed one")
    func rebuildDecidesFromTheBarRead() {
        let (snapshot, table) = bar()
        // O comes from MenuBarAgent's drawn bar (DrawnOnlyItems), at its drawn frame; it isn't table-listed.
        let o = item("o", "O", x: 900, pid: 21), d = item("d", "D", x: 1200, pid: 22)
        let e = item("e", "E", x: 1230, pid: 23), f = item("f", "F", x: 1260, pid: 24)
        let stuck = item("s", "S", x: -1, pid: 25, onScreen: false)
        let listed = item("l", "Item-1", x: 950, pid: 26)
        let live = [o, d, e, f, stuck, listed]
        #expect(!live.contains { $0.isNativeOverflowControl }, "the walk never lists the chevron")
        let places = LayoutBackups.places(of: live, on: snapshot, table: table, key: key)
        #expect(places[o.uniqueIdentifier] == .overflow && places[d.uniqueIdentifier] == .bar)
        // The record has E left of D; the bar draws D left of E. F is where the record has it.
        // O (overflowed) is out of place in the record too: it is an anchor, never named.
        let record: [MenuBarSectionName: [String]] = [.visible: [e, o, d, f].map(\.canonicalIdentifier)]
        let ids = { (items: [MenuBarItem]) in Set(items.map(\.canonicalIdentifier)) }
        let moved = LayoutBackups.rebuildMoved(
            shown: [.visible: live], places: places, record: record, recordSection: [:],
            listedOnly: (listed: [listed.canonicalIdentifier], switchedOff: [])
        )
        #expect(moved == ids([d, e, stuck]))
        // Round 4, 1: without a bar read nothing is named, not even the stuck item: it may be one of the overflow's.
        let blind = LayoutBackups.rebuildMoved(
            shown: [.visible: live], places: nil, record: record, recordSection: [:], listedOnly: (listed: [], switchedOff: [])
        )
        #expect(blind.isEmpty)
        // An item the record puts in another section is named; a switched-off app's parked item isn't.
        let toHidden = LayoutBackups.rebuildMoved(
            shown: [.visible: [f, stuck]], places: places, record: [:], recordSection: [f.canonicalIdentifier: .hidden],
            listedOnly: (listed: [], switchedOff: [stuck.canonicalIdentifier])
        )
        #expect(toHidden == ids([f]))
        // Round 3: an item parked at the sentinel that the bar read places in the overflow is an anchor, not stuck.
        let parkedInOverflow = item("o", "O", x: MenuBarItemGeometry.transientSentinelX, pid: 21)
        let overflowPlaces = LayoutBackups.places(of: [parkedInOverflow], on: snapshot, table: table, key: key)
        #expect(overflowPlaces[parkedInOverflow.uniqueIdentifier] == .overflow, "its key is in the overflow on this read")
        let parked = LayoutBackups.rebuildMoved(
            shown: [.visible: [parkedInOverflow, stuck]], places: overflowPlaces, record: [:], recordSection: [:],
            listedOnly: (listed: [], switchedOff: [])
        )
        #expect(parked == ids([stuck]))
    }

    // MARK: Restore's report

    /// Round 2, 2: a backup taken with Hidden revealed named Hidden items as having no room; an Apple module since
    /// removed was named because MenuBarAgent runs; a restore that wrote nothing said "Restored: wrote 0".
    @Test("A restore notes only Visible items it can see now: in the overflow (no room) or not drawn, and says when nothing changed")
    func aRestoreNotesOnlyWhatTheBarShows() {
        let (snapshot, table) = bar()
        let o = item("o", "O", x: 900, pid: 21), d = item("d", "D", x: 1200, pid: 22)
        let hidden = item("h", "H", x: 1300, pid: 27), missing = item("m", "M", x: 1330, pid: 28)
        var backup = LayoutBackups.backup(
            itemSectionMap: [o, d, missing].reduce(into: [:]) { $0[$1.canonicalIdentifier] = "visible" }
                .merging([hidden.canonicalIdentifier: "hidden", "com.example.gone:G": "visible"]) { $1 },
            itemOrder: [:], pinnedHidden: [], pinnedAlwaysHidden: [], table: nil, reason: .beforeProfileApply, build: "test"
        )
        backup.drawn = [o, d, hidden, missing].map(\.canonicalIdentifier) + ["com.example.gone:G"]
        // H was drawn (Hidden revealed) but is Hidden in the backup; G is gone; M is listed and not drawn.
        let live = [o, d, hidden, missing]
        let places = LayoutBackups.places(of: live, on: snapshot, table: table, key: key)
        let found = LayoutBackups.offBar(of: backup, live: live, places: places)
        #expect(found.inOverflow.map(\.canonicalIdentifier) == [o.canonicalIdentifier])
        #expect(found.offBar.map(\.canonicalIdentifier) == [missing.canonicalIdentifier])

        let nothing = LayoutBackups.Outcome(keysWritten: 0, sectionsChanged: 0, absent: 0, inOverflow: ["Gate O"], offBar: ["Gate M"])
        let said = LayoutBackups.restoreSummary(of: nothing)
        #expect(said.hasPrefix("Nothing was changed."))
        #expect(said.contains("Gate O is in macOS’s overflow now, though it was on the menu bar in this backup: the bar has no room for it."))
        #expect(said.contains("Gate M was on the menu bar in this backup but isn’t drawn there now."))
        let wrote = LayoutBackups.Outcome(keysWritten: 1, sectionsChanged: 2, pinnedChanged: 1, absent: 0, offBar: ["A", "B"])
        let summary = LayoutBackups.restoreSummary(of: wrote)
        #expect(summary.hasPrefix("Restored: wrote 1 order position and changed the section of 2 items."))
        #expect(summary.contains("Changed 1 pinned app."))
        #expect(summary.contains("A and B were on the menu bar in this backup but aren’t drawn there now."))
        #expect(LayoutBackups.summary(of: LayoutBackups.Outcome(keysWritten: 2, sectionsChanged: 1, absent: 0))
            .hasPrefix("Wrote 2 order positions and changed the section of 1 item."))
    }

    /// Round 2, 7, seen live: the writer wrote PA 618 → 760 → 618 in one restore, and Tools said it wrote it.
    /// Round 3, 10: the "before" is the writer's own first one, so a key another pass moved meanwhile still counts.
    @Test("A restore counts the keys the writer changed that end with another value than the writer first found")
    func writtenCountsNetChanges() {
        let report = LayoutApplyReport()
        LayoutApplyReport.$current.withValue(report) {
            LayoutApplyReport.current?.noteOutcome(Self.committed([
                PositionChange(key: ItemKey("a"), from: 618, to: 760), PositionChange(key: ItemKey("b"), from: 199, to: 254),
            ]))
            LayoutApplyReport.current?.noteOutcome(Self.committed([
                PositionChange(key: ItemKey("a"), from: 760, to: 618), PositionChange(key: ItemKey("c"), from: 300, to: 200),
            ]))
        }
        // a went back; b changed; c was 200 before the apply, another pass moved it to 300, and the writer put it back.
        #expect(report.changedKeys(after: ["a": 618, "b": 254, "c": 200]) == 2)
        #expect(report.writtenKeys == ["a", "b", "c"])
    }

    /// The writer's report of one committed write (OrderTableWriter, PRF-019).
    private static func committed(_ changes: [PositionChange]) -> OrderWriteOutcome {
        OrderWriteOutcome(disposition: .committed, planned: changes, committed: changes, possiblyTouched: changes)
    }

    // MARK: Round 3 wiring

    /// Round 3, 2: a hosted profile apply or import saved into, and pruned, the host's own backups.
    @Test("While a test hosts the app, a change saves its backup only into a folder it was given")
    func hostedTestsSaveNoBackups() {
        let given = URL(fileURLWithPath: "/tmp/given", isDirectory: true)
        let hosted = ["XCTestBundlePath": "/tmp/Tests.xctest"]
        #expect(LayoutBackups.savingFolder(nil, environment: hosted) == nil)
        #expect(LayoutBackups.savingFolder(given, environment: hosted) == given)
        #expect(LayoutBackups.savingFolder(nil, environment: [:]) == LayoutBackups.directory())
    }

    /// Round 3, 4: Rebuild decided what it may move before the apply held the lane, from an older bar.
    @Test("Rebuild's edit is worked out when the apply evaluates it, from the bar as it is then")
    func rebuildsEditIsDeferred() {
        let appState = AppState()
        let parked = item("p", "P", x: MenuBarItemGeometry.transientSentinelX, pid: 31, onScreen: false)
        appState.itemManager.itemCache[.visible] = [parked]
        let bar = PlaceBox()
        let edit = LayoutBackups.rebuildEdit(appState: appState) { items in
            Dictionary(uniqueKeysWithValues: items.map { ($0.uniqueIdentifier, bar.place) })
        }
        // When Rebuild asked, P was parked off the bar; by the time the apply holds the lane, it's in the overflow.
        bar.place = .overflow
        #expect(edit()?.edit?.moved.contains(parked.canonicalIdentifier) == false)
        bar.place = .hidden
        #expect(edit()?.edit?.moved.contains(parked.canonicalIdentifier) == true)
    }

    /// Round 3, 5: a superseded apply reports it, so a restore says it was replaced.
    @Test("An apply cancelled before it holds the lane marks its report as superseded")
    func aSupersededApplyIsReported() async {
        let appState = AppState()
        let report = LayoutApplyReport()
        await Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            _ = await LayoutApplyReport.$current.withValue(report) {
                await appState.itemManager.applyProfileLayout(
                    pinnedHidden: [], pinnedAlwaysHidden: [], sectionOrder: [:], itemSectionMap: [:], itemOrder: ["visible": ["com.example.a:A"]]
                )
            }
        }.value
        #expect(report.superseded)
    }

    /// Round 3, 5: restoring the oldest backup of a full ring, whose own "before restore" save prunes, keeps it even
    /// when the apply then fails.
    @Test("Restoring the oldest of a full ring keeps it, even when the apply fails")
    func aFailedRestoreKeepsTheOldest() async throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let saved = try (0 ..< LayoutBackups.keep).map { try #require(try LayoutBackups.save(backup($0), in: folder)) }
        let oldest = try #require(saved.first)
        let requests = LayoutBackups.BackupRequests()
        requests.seed = backup(500)
        await LayoutBackups.$asked.withValue(requests) {
            _ = try? await LayoutBackups.restore(oldest, appState: AppState(), folder: folder, preflight: {}, places: { _ in [:] })
        }
        // Round 4, 5: only BackupWriter's in-progress set (beginRestore) spares it; the save has no sparing of its own.
        #expect(LayoutBackups.list(in: folder).count == LayoutBackups.keep + 1, "the seeded save was written and pruned")
        #expect(FileManager.default.fileExists(atPath: oldest.path))
        #expect(await !LayoutBackups.BackupWriter.shared.isSpared(oldest), "a failed restore ends its sparing too")
    }

    // MARK: The ring

    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "LayoutBackupsRoundTwoTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private func backup(_ index: Int, automatic: Bool = false) -> LayoutBackup {
        LayoutBackups.backup(
            itemSectionMap: [:], itemOrder: ["hidden": ["com.example.a:A\(index)"]], pinnedHidden: [], pinnedAlwaysHidden: [],
            table: nil, reason: .beforeProfileApply, build: "test", automatic: automatic,
            now: Date(timeIntervalSince1970: 1_800_000_000 + TimeInterval(index))
        )
    }

    /// Round 2, 3: the "before restore" save pruned the oldest backup of a full ring, the one being restored.
    @Test("Saving before a restore never prunes the backup being restored, even the oldest of a full ring")
    func theRestoredBackupIsSpared() throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let saved = try (0 ..< LayoutBackups.keep).map { try #require(try LayoutBackups.save(backup($0), in: folder)) }
        let oldest = try #require(saved.first)
        _ = try LayoutBackups.save(backup(100), in: folder, sparing: [oldest])
        #expect(FileManager.default.fileExists(atPath: oldest.path))
        _ = try LayoutBackups.save(backup(101), in: folder)
        #expect(!FileManager.default.fileExists(atPath: oldest.path), "pruned once it isn't spared")
    }

    /// Round 3: a profile apply, an import, a reset or Rebuild during a restore pruned the backup being restored.
    @Test("While a restore runs, every save spares the backup it restores")
    func aRestoreInProgressIsSparedByEverySave() async throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let saved = try (0 ..< LayoutBackups.keep).map { try #require(try LayoutBackups.save(backup($0), in: folder)) }
        let oldest = try #require(saved.first)
        let writer = LayoutBackups.BackupWriter.shared
        let lease = await writer.acquireLease(for: oldest)
        _ = await writer.save(backup(100), reason: .beforeRebuild, in: folder)
        #expect(FileManager.default.fileExists(atPath: oldest.path))
        await writer.release(lease)
        _ = await writer.save(backup(101), reason: .beforeProfileApply, in: folder)
        #expect(!FileManager.default.fileExists(atPath: oldest.path), "pruned once the restore ended")
    }

    @Test("A verified deduplicated backup is spared until all leases end")
    func matchingBackupIsLeasedBeforeReturning() async throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let writer = LayoutBackups.BackupWriter()
        let original = await writer.save(backup(0), reason: .beforeProfileApply, in: folder, acquireLease: true)
        let url = try #require(original.recoverableURL)
        let first = try #require(original.lease)
        let same = await writer.save(backup(0), reason: .beforeProfileApply, in: folder, acquireLease: true)
        guard case let .unchanged(matched) = same.result else {
            Issue.record("Expected the same backup to match, got \(same.result)")
            return
        }
        // The listing names the folder through its resolved path (/private/var for a temporary folder).
        #expect(matched.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path)
        let second = try #require(same.lease)
        #expect(second.id != first.id)
        #expect(await writer.isSpared(url))

        await writer.release(first)
        await writer.release(first)
        for index in 1 ... LayoutBackups.keep + 1 {
            _ = await writer.save(backup(index), reason: .beforeProfileApply, in: folder)
        }
        #expect(LayoutBackups.load(url, in: folder) != nil)
        await writer.release(second)
        _ = await writer.save(backup(LayoutBackups.keep + 2), reason: .beforeProfileApply, in: folder)
        #expect(LayoutBackups.load(url, in: folder) == nil)
    }

    /// Round 3: a superseded apply, or a cancelled one, is reported as such, not as nothing changed.
    /// Round 4, 5: the task isn't cancelled; the lane refuses the apply, so only the report says it was superseded.
    @Test("A restore whose apply a newer one supersedes in the lane reports it was replaced")
    func aCancelledRestoreSaysSo() async throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try #require(try LayoutBackups.save(backup(1), in: folder))
        let appState = AppState()
        let lane = LayoutApplyReport.LaneRefusal()
        let result: LayoutBackups.RestoreError? = await LayoutApplyReport.$laneRefusal.withValue(lane) {
            do {
                _ = try await LayoutBackups.restore(url, appState: appState, folder: folder, preflight: {}, places: { _ in [:] })
                return nil
            } catch {
                return error as? LayoutBackups.RestoreError
            }
        }
        #expect(result == .cancelled)
        // Round 5, 4: a restore reaches the lane with its own layout, the backup's, read there; its edit is the profile's own.
        #expect(lane.sources == [.backupRestore])
        let carried = try #require(lane.overrides.first.flatMap { $0 })
        #expect(lane.overrides.count == 1)
        #expect(carried().map { $0.edit == nil && $0.itemOrder == backup(1).itemOrder } == true)
    }

    @Test("A backup is compared with the newest of its own ring, the folder is kept at 0700, and an oversized file is pruned first")
    func ringRules() throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        #expect(try LayoutBackups.save(backup(1), in: folder) != nil)
        #expect(try LayoutBackups.save(backup(1, automatic: true), in: folder) != nil, "the other ring's newest isn't compared")
        #expect(try LayoutBackups.save(backup(1), in: folder) == nil)
        let permissions = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int
        #expect(permissions == 0o700)
        let huge = folder.appending(path: "layout-user-00000000-000000-000-beforeImport-huge.json")
        try Data(count: LayoutBackups.maxFileSize + 1).write(to: huge)
        LayoutBackups.prune(folder, ring: .user, keeping: 1)
        #expect(!FileManager.default.fileExists(atPath: huge.path))
        #expect(LayoutBackups.list(in: folder).count == 2)
    }

    @Test("Protected items are MenuBarAgent's anchored modules and Rebrab's controls, and a section over the import cap is refused")
    func validationRules() {
        #expect(LayoutBackups.isProtected("com.apple.MenuBarAgent:BentoBox-0"))
        #expect(LayoutBackups.isProtected("com.apple.MenuBarAgent:com.apple.menuextra.clock"))
        #expect(!LayoutBackups.isProtected("com.example.app:Clock"), "another app's item named Clock")
        var big = backup(1)
        big.itemOrder["hidden"] = (0 ... ProfileImportPolicy.maxIdentifiersPerSection).map { "com.example.a:A\($0)" }
        #expect(!LayoutBackups.validate(big))
        #expect(LayoutBackups.validate(backup(1)))
    }

    /// Round 2, 10: the pane shows Rebuild and Layout backups only with the table grant; Search offered them anyway.
    @Test("Search offers Tools' layout rows only while the app can read the order table")
    func searchFollowsTheTableGrant() {
        let model = SearchModel()
        model.searchText = "Rebuild Saved Layout"
        let offered = { model.displayedGroups.flatMap(\.entries).contains { $0.id == "tools.resetMenuBarLayoutPositions" } }
        #expect(offered())
        model.isLayoutTableReadable = false
        #expect(!offered())
    }

    // MARK: The hooks

    /// Round 2, 12: every change that rewrites the layout asks for its backup first.
    /// A reset's hook (executeReset) needs the item manager's app state, which only the app's setup gives it, so
    /// this test can't reach it. A profile apply whose arrangement is already in place changes only settings and asks
    /// for none (PRF-019). ProfileApplyRepliesTests.arrangementApplyTakesItsOwnBackup sees an arrangement apply ask for
    /// `.beforeProfileApply` through the production backup, and LayoutBackupsRoundFourTests its drawn-bar rule.
    @Test("An import and a restore each ask for a backup; a settings-only profile apply doesn't")
    func everyChangeAsksForABackup() async throws {
        let requests = LayoutBackups.BackupRequests()
        let appState = AppState()
        let profiles = try ProfileTestDirectory.make(seeding: [])
        defer { try? FileManager.default.removeItem(at: profiles) }
        let manager = ProfileManager(profilesDirectory: profiles)
        manager.appState = appState
        try await LayoutBackups.$asked.withValue(requests) {
            let id = try manager.saveProfile(name: "Hook", from: appState)
            manager.applyProfile(try manager.loadProfile(id: id), to: appState, relaunchesApps: false)
            _ = await manager.layoutTask?.value

            let file = FileManager.default.temporaryDirectory.appending(path: "hook-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: file) }
            try manager.exportProfile(id: id, to: file)
            try manager.importProfile(from: file)

            let folder = folder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let url = try #require(try LayoutBackups.save(backup(1), in: folder))
            _ = try? await LayoutBackups.restore(url, appState: appState, folder: folder, preflight: {}, places: { _ in [:] })
            #expect(await !LayoutBackups.BackupWriter.shared.isSpared(url), "the restore stops sparing its backup once it ends")
        }
        #expect(requests.reasons == [.beforeImport, .beforeRestore])
        await LayoutBackups.BackupWriter.shared.flush()
    }
}
