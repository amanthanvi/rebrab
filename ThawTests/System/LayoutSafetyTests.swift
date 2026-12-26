//
//  LayoutSafetyTests.swift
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

/// M2 S7: layout backups, Control Center's switches, recovery of what Rebrab switched off, the Input and Time
/// Machine replacements, and the checklist.
@MainActor
struct LayoutSafetyTests {
    // MARK: Layout backups (MB-LAY-017, SET-009)

    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "LayoutSafetyTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private func sample(_ reason: LayoutBackup.Reason = .beforeProfileApply, at seconds: TimeInterval = 0, automatic: Bool = false,
                        hidden: [String] = ["com.example.a:A"]) -> LayoutBackup {
        LayoutBackups.backup(
            itemSectionMap: ["com.example.c:C": "alwaysHidden"],
            itemOrder: ["visible": ["com.example.b:B"], "hidden": hidden, "alwaysHidden": []],
            pinnedHidden: ["com.example.z", "com.example.a"],
            pinnedAlwaysHidden: [],
            table: ["status:com.example.a::A": 300],
            reason: reason,
            build: "com.amanthanvi.rebrab.dev",
            automatic: automatic,
            now: Date(timeIntervalSince1970: 1_800_000_000 + seconds)
        )
    }

    /// Distinct layouts, so no save is skipped as the same as the newest.
    private func distinct(_ index: Int, automatic: Bool = false) -> LayoutBackup {
        sample(at: TimeInterval(index), automatic: automatic, hidden: ["com.example.a:A\(index)"])
    }

    @Test("A backup keeps each item's section and order, an assigned item no order lists included")
    func backupShape() {
        let backup = sample()
        #expect(backup.itemSectionMap == ["com.example.b:B": "visible", "com.example.a:A": "hidden", "com.example.c:C": "alwaysHidden"])
        #expect(backup.itemOrder == ["visible": ["com.example.b:B"], "hidden": ["com.example.a:A"]])
        #expect(backup.pinnedHiddenBundleIDs == ["com.example.a", "com.example.z"])
        #expect(backup.itemCount == 3)
    }

    @Test("Backups are listed newest first and only the newest 10 of a ring are kept")
    func keepsTheNewestTen() throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        for index in 0 ..< 12 {
            try LayoutBackups.save(distinct(index), in: folder)
        }
        let listed = LayoutBackups.list(in: folder)
        #expect(listed.count == LayoutBackups.keep)
        #expect(listed.first?.backup.created == Date(timeIntervalSince1970: 1_800_000_011))
        #expect(listed.last?.backup.created == Date(timeIntervalSince1970: 1_800_000_002))
        #expect(listed.first?.backup == distinct(11))
    }

    /// Council round 1 on #33, 5: a busy trigger's automatic backups pushed out the user's, and an unchanged layout
    /// was saved again and again.
    @Test("Automatic backups have their own ring, and a backup the same as the newest isn't saved")
    func ringsAndDuplicates() throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        for index in 0 ..< 3 {
            try LayoutBackups.save(distinct(index), in: folder)
        }
        for index in 10 ..< 25 {
            try LayoutBackups.save(distinct(index, automatic: true), in: folder)
        }
        let listed = LayoutBackups.list(in: folder)
        #expect(listed.filter { $0.backup.automatic != true }.count == 3, "the user's three survive fifteen automatic ones")
        #expect(listed.filter { $0.backup.automatic == true }.count == LayoutBackups.keep)
        let names = listed.map(\.url.lastPathComponent)
        #expect(names.filter { $0.hasPrefix("layout-auto-") }.count == LayoutBackups.keep)
        // The same layout as the newest, saved again a second later, is skipped.
        var again = distinct(24, automatic: true)
        again.created = Date(timeIntervalSince1970: 1_800_000_100)
        #expect(try LayoutBackups.save(again, in: folder) == nil)
        // Two saves in one millisecond don't collide.
        let first = try #require(try LayoutBackups.save(distinct(40), in: folder))
        let second = try #require(try LayoutBackups.save(sample(at: 40, hidden: ["com.example.other:O"]), in: folder))
        #expect(first != second)
    }

    @Test("The duplicate check uses the file's ring, including legacy user backups, in the full list's order", .scratchDefaults)
    func ringListings() throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let user = "layout-user-a.json", legacy = "layout-20260101.json", automatic = "layout-auto-b.json"
        try encoder.encode(distinct(1)).write(to: folder.appending(path: legacy))
        try encoder.encode(sample(at: 1)).write(to: folder.appending(path: user))
        // The file name decides the ring even when the contents omit the automatic flag.
        try encoder.encode(distinct(2)).write(to: folder.appending(path: automatic))
        try Data("invalid".utf8).write(to: folder.appending(path: "layout-user-z.json"))

        #expect(LayoutBackups.list(in: folder, ring: .user).map(\.url.lastPathComponent) == [user, legacy])
        #expect(LayoutBackups.list(in: folder, ring: .automatic).map(\.url.lastPathComponent) == [automatic])
        #expect(LayoutBackups.list(in: folder).map(\.url.lastPathComponent) == [automatic, user, legacy])
        #expect(try LayoutBackups.save(sample(at: 3), in: folder) == nil)
        #expect(try LayoutBackups.save(distinct(2, automatic: true), in: folder) == nil)
    }

    @Test("Pruning touches only its ring's backup files: foreign files survive, and the file just written is kept")
    func pruningIsScoped() throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let foreign = folder.appending(path: "notes.json"), other = folder.appending(path: "zz-layout.txt")
        try Data("{}".utf8).write(to: foreign)
        try Data("x".utf8).write(to: other)
        for index in 0 ..< 12 {
            try LayoutBackups.save(distinct(index), in: folder)
        }
        #expect(FileManager.default.fileExists(atPath: foreign.path) && FileManager.default.fileExists(atPath: other.path))
        // A backup older than all the others still survives the prune of its own save.
        let oldest = try #require(try LayoutBackups.save(sample(at: -100, hidden: ["com.example.old:O"]), in: folder))
        #expect(FileManager.default.fileExists(atPath: oldest.path))
    }

    @Test("Files are written 0600 in a 0700 folder")
    func permissions() throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try #require(try LayoutBackups.save(sample(), in: folder))
        let file = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        let dir = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int
        #expect(file == 0o600 && dir == 0o700)
    }

    @Test("A backup that's corrupt, newer, empty, names an unknown section or conceals a protected item, a link, or a file outside the folder isn't listed or restored")
    func invalidBackupsAreRefused() throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        func write(_ backup: LayoutBackup, _ name: String) throws {
            try encoder.encode(backup).write(to: folder.appending(path: name))
        }
        var newer = sample()
        newer.version = LayoutBackup.formatVersion + 1
        try write(newer, "layout-user-newer.json")
        var unknown = sample()
        unknown.itemOrder["somewhere"] = ["com.example.q:Q"]
        try write(unknown, "layout-user-unknown.json")
        var empty = sample()
        empty.itemSectionMap = [:]
        empty.itemOrder = [:]
        try write(empty, "layout-user-empty.json")
        try write(sample(hidden: ["com.apple.MenuBarAgent:com.apple.menuextra.clock"]), "layout-user-clock.json")
        try write(sample(hidden: ["com.amanthanvi.rebrab.dev:Thaw.ControlItem.Visible"]), "layout-user-control.json")
        try Data("not json".utf8).write(to: folder.appending(path: "layout-user-corrupt.json"))
        let good = folder.appending(path: "layout-user-good.json")
        try write(sample(at: 5), "layout-user-good.json")
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "layout-user-link.json"), withDestinationURL: good)
        #expect(LayoutBackups.list(in: folder).map(\.url.lastPathComponent) == ["layout-user-good.json"])
        let elsewhere = self.folder()
        defer { try? FileManager.default.removeItem(at: elsewhere) }
        #expect(LayoutBackups.load(good, in: elsewhere) == nil, "a URL outside the backups folder")
        #expect(LayoutBackups.load(good, in: folder) != nil)
    }

    @Test("A restore counts the items the bar lists now and those that come back with their apps")
    func restoreCoverage() {
        let coverage = LayoutBackups.coverage(of: sample(), listed: ["com.example.a:A", "com.example.b:B", "com.example.x:X"])
        #expect(coverage.placed == 2 && coverage.absent == 1)
    }

    @Test("File names sort in time order")
    func stampsSort() {
        let early = LayoutBackups.fileStamp(Date(timeIntervalSince1970: 1_800_000_000.5))
        let late = LayoutBackups.fileStamp(Date(timeIntervalSince1970: 1_800_000_001))
        #expect(early < late)
        #expect(early.hasSuffix("-500"))
    }

    // MARK: Rebuild and restore (MB-LAY-016, MB-SEC-064)

    /// Council round 1 on #33, 4: without the table grant or while stood down, a restore and a rebuild said they had
    /// worked; they refuse up front now, and write no backup.
    @Test("Without the table grant, or stood down, restore and rebuild refuse before changing anything", .scratchDefaults)
    func refusalsComeFirst() async throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let backup = try #require(try LayoutBackups.save(sample(at: 3), in: folder))
        let appState = AppState()
        for refusal in [LayoutBackups.RestoreError.noTableGrant, .stoodDown("Bartender is running")] {
            await #expect(throws: refusal) {
                _ = try await LayoutBackups.restore(backup, appState: appState, folder: folder, preflight: { throw refusal })
            }
            await #expect(throws: refusal) {
                _ = try await LayoutBackups.rebuild(appState: appState, folder: folder, preflight: { throw refusal })
            }
        }
        #expect(LayoutBackups.list(in: folder).count == 1, "no backup was written")
        // Seen live: with nothing in Rebrab's section record, Rebuild has no layout to write, and says so rather than
        // that the bar already matches.
        #expect(LayoutBackups.RestoreError.noSavedLayout.errorDescription?.contains("no saved layout") == true)
        // The mechanism's own check: stood down, then no grant.
        let directory = folder.appending(path: "mechanism")
        let control = MenuBarController(
            stateDirectory: directory, preferences: InMemoryPreferences(), home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: EmptyBar(), requiresGrants: true
        )
        let mechanism = MenuBarMechanism(testing: control)
        #expect(throws: LayoutBackups.RestoreError.noTableGrant) { try LayoutBackups.preflight(mechanism) }
        mechanism.standDown(because: "a test")
        #expect(throws: LayoutBackups.RestoreError.stoodDown("a test")) { try LayoutBackups.preflight(mechanism) }
    }

    private struct EmptyBar: BarReading {
        func snapshot() throws -> MenuBarSnapshot { MenuBarSnapshot(agentPID: 1, barFrame: nil, items: []) }
        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot { try snapshot() }
    }

    // MARK: Control Center's switches (MB-SEC-023, 024)

    @Test("Apps Rebrab switched off itself aren't the user's doing")
    func switchedOffInSystemSettings() {
        let reading = MenuBarAllowState.Reading(
            allowed: ["com.example.on": true, "com.example.user": false, "com.example.rebrab": false],
            switchedOffByRebrab: ["com.example.rebrab"]
        )
        #expect(reading.switchedOffInSystemSettings == ["com.example.user"])
    }

    /// Seen live: a restore that recorded 21 items where they already showed said it changed the section of 21.
    @Test("A restore counts only items that show in another section, not ones newly recorded where they showed")
    func sectionsChangedCountsMovesOnly() {
        let before: [String: MenuBarSectionName] = ["a:A": .visible, "b:B": .visible, "c:C": .hidden]
        let now: [String: MenuBarSectionName] = ["a:A": .visible, "b:B": .hidden, "c:C": .hidden]
        #expect(LayoutBackups.sectionsChanged(before) { now[$0] ?? .visible } == 1)
    }

    @Test("Recovery restores only what Rebrab's record says it switched off; the others are listed for System Settings")
    func recoveryRestoresOnlyRebrabsOwn() throws {
        let tracked = try SwitchFixtures.tracked(["com.example.on": true, "com.example.user": false, "com.example.rebrab": false, "com.example.back": true])
        var journal = Journal()
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        journal.recordTrackedWrite(bundleID: "com.example.rebrab", previous: true, written: false, at: at)
        journal.recordTrackedWrite(bundleID: "com.example.back", previous: true, written: false, at: at)
        let inventory = NativeVisibilityRecoveryModel.inventory(tracked: tracked, journal: journal)
        #expect(inventory.disabled == ["com.example.rebrab", "com.example.user"])
        #expect(inventory.recorded == ["com.example.rebrab": at], "an entry already back on isn't restored again")
    }

    @Test("Layout names the running apps switched off, once each, in order")
    func switchedOffNames() {
        let running: [(bundleID: String?, name: String?)] = [("com.example.b", "Beta"), ("com.example.a", "Alpha"), ("com.example.a", "Alpha"), (nil, "X")]
        #expect(SystemSwitchWatch.names(switchedOff: ["com.example.a", "com.example.b", "com.example.gone"], running: running) == ["Alpha", "Beta"])
    }

    @Test("Apps switched off in System Settings rank after Rebrab's own switch, items out of reach and out of room")
    func switchedOffBanner() {
        #expect(LayoutBanner.mostSerious(isDeniedBySystem: false, hasSwitchedOffApps: true, hasItemsOutOfReach: true, isOutOfRoom: true, hasScreenRecording: false) == .outOfReach)
        #expect(LayoutBanner.mostSerious(isDeniedBySystem: true, hasSwitchedOffApps: true, hasItemsOutOfReach: false, isOutOfRoom: false, hasScreenRecording: true) == .deniedBySystem)
    }

    // MARK: Replacements (MB-SEC-020, 021)

    @Test("Neither the Input menu nor Time Machine is ever replaced: macOS hides neither (L2)")
    func replacementsFollowWhatMacOSHides() {
        #expect(!SystemExtraTakeoverCoordinator.isChosen(.textInput, enabled: true, skipped: []))
        #expect(!SystemExtraTakeoverCoordinator.isChosen(.timeMachine, enabled: true, skipped: []))
        #expect(SystemExtraTakeoverCoordinator.isChosen(.focus, enabled: true, skipped: []))
    }

    // MARK: Checklist (ONB-018)

    @Test("The checklist names apps outside /Applications, switched off, or updated while running")
    func checklist() {
        let launched = Date(timeIntervalSince1970: 1000)
        let apps = [
            MacOSChecklist.App(bundleID: "a", name: "Outside", bundlePath: "/Users/x/Downloads/Outside.app", launchDate: launched, bundleModified: launched, hasItems: true),
            MacOSChecklist.App(bundleID: "b", name: "Updated", bundlePath: "/Applications/Updated.app", launchDate: launched, bundleModified: launched + 60, hasItems: true),
            MacOSChecklist.App(bundleID: "c", name: "Off", bundlePath: "/Applications/Off.app", launchDate: nil, bundleModified: nil, hasItems: false),
            MacOSChecklist.App(bundleID: "d", name: "NoItems", bundlePath: "/tmp/NoItems.app", launchDate: launched, bundleModified: launched + 60, hasItems: false),
        ]
        let findings = Dictionary(uniqueKeysWithValues: MacOSChecklist.findings(
            rebrabPath: "/Applications/Rebrab.app", apps: apps, itemsKnown: true, switchedOff: ["c"]
        ).map { ($0.check, $0) })
        #expect(findings[.rebrabInApplications]?.isOK == true)
        #expect(findings[.appsOutsideApplications]?.apps == ["Outside"])
        #expect(findings[.updatedSinceLaunch]?.apps == ["Updated"])
        #expect(findings[.switchedOffInSystemSettings]?.apps == ["Off"])
        let unknown = MacOSChecklist.findings(rebrabPath: "/tmp/Rebrab.app", apps: [], itemsKnown: true, switchedOff: nil)
        #expect(unknown.first { $0.check == .switchedOffInSystemSettings }?.isKnown == false)
        #expect(unknown.first { $0.check == .rebrabInApplications }?.isOK == false)
    }
}
