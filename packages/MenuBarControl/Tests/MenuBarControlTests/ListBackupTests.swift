import Foundation
import Testing
@testable import MenuBarControl
@testable import MenuBarControlCore

/// PR #33 council round 1, items 6 and 7: a copy of Control Center's list before every write that changes it,
/// the recovery screen's selective restore, and the journal file's own checks.
@Suite struct ListBackupTests {
    let container = PreferenceContainer.controlCenter(home: "/nonexistent")

    func list(_ allowed: [String: Bool]) -> TrackedApplications {
        TrackedApplications(pairs: allowed.sorted { $0.key < $1.key }.map { bundleID, isAllowed in
            .init(key: .dictionary(["bundle": .dictionary(["_0": .string(bundleID)])]), value: .dictionary(["isAllowed": .bool(isAllowed)]))
        })
    }

    func make(_ allowed: [String: Bool]) throws -> (MenuBarController, InMemoryPreferences, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mbc-backups-\(UUID().uuidString)")
        let preferences = InMemoryPreferences([container: [TrackedApplications.preferenceKey: try list(allowed).plist()]])
        let controller = MenuBarController(stateDirectory: directory, preferences: preferences, home: "/nonexistent", lock: testLock,
                                           requiresGrants: false)
        return (controller, preferences, directory)
    }

    func backups(_ controller: MenuBarController) -> ControlCenterListBackups {
        ControlCenterListBackups(directory: ControlCenterListBackups.directory(in: controller.stateDirectory))
    }

    func saved(_ url: URL) throws -> TrackedApplications {
        try TrackedApplications(plist: PlistValue(foundation: PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)))
    }

    @Test func everyChangingWriteKeepsTheListAsItWasJustBefore() throws {
        let (controller, _, directory) = try make(["com.example.a": true, "com.example.b": true])
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try controller.allowance.setAllowed(false, bundleID: "com.example.a")
        #expect(try backups(controller).list().map(saved) == [list(["com.example.a": true, "com.example.b": true])])

        _ = try controller.allowance.setAllowed(false, bundleID: "com.example.a")
        #expect(backups(controller).list().count == 1, "a write that changes nothing keeps no copy")

        let report = controller.restore(scope: .trackedOnly)
        #expect(report.failures.isEmpty)
        let copies = backups(controller).list()
        #expect(copies.count == 2)
        #expect(try saved(copies[0]) == list(["com.example.a": false, "com.example.b": true]), "newest first: the list before the restore")

        _ = try controller.allowance.forget(bundleID: "com.example.b", isRunning: false)
        #expect(backups(controller).list().count == 3)
    }

    @Test func copiesArePrivate() throws {
        let (controller, _, directory) = try make(["com.example.a": true])
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try controller.allowance.setAllowed(false, bundleID: "com.example.a")
        let folder = backups(controller).directory
        let file = try #require(backups(controller).list().first)
        #expect(try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int == 0o700)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
    }

    @Test func aCopyThatCannotBeWrittenStopsTheWrite() throws {
        let (controller, preferences, directory) = try make(["com.example.a": true])
        defer { try? FileManager.default.removeItem(at: directory) }
        // A file where the folder should be: the copy fails.
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data().write(to: backups(controller).directory)
        #expect(throws: (any Error).self) { try controller.allowance.setAllowed(false, bundleID: "com.example.a") }
        #expect(preferences.writeCount == 0)
        #expect(try controller.journal.load().tracked.isEmpty, "nothing journaled either")
    }

    /// Council round 2, finding 8: a copy that can't be written doesn't block switching apps back on.
    func breakBackups(_ controller: MenuBarController) throws {
        let folder = backups(controller).directory
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: folder)
    }

    @Test func aRestoreOnlyWriteGoesAheadWithoutACopy() throws {
        let (controller, preferences, directory) = try make(["com.example.a": true, "com.example.b": true])
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try controller.allowance.setAllowed(false, bundleID: "com.example.a")
        _ = try controller.allowance.setAllowed(false, bundleID: "com.example.b")
        try breakBackups(controller)

        let report = controller.restore(scope: .trackedOnly, only: ["com.example.a"])
        #expect(report.failures.isEmpty)
        #expect(report.tracked?.replayed.map(\.key) == ["com.example.a"])
        var now = try TrackedApplications(plist: preferences.externalRead(TrackedApplications.preferenceKey, in: container))
        #expect(now.isAllowed(bundleID: "com.example.a") == true)
        #expect(Set(try controller.journal.load().tracked.keys) == ["com.example.b"])

        let full = controller.restore(scope: .trackedOnly)
        #expect(full.failures.isEmpty)
        now = try TrackedApplications(plist: preferences.externalRead(TrackedApplications.preferenceKey, in: container))
        #expect(now.isAllowed(bundleID: "com.example.b") == true)
        #expect(try controller.journal.load().tracked.isEmpty)
    }

    @Test func aHideStillRefusesWithoutACopy() throws {
        let (controller, preferences, directory) = try make(["com.example.a": false, "com.example.b": true])
        defer { try? FileManager.default.removeItem(at: directory) }
        try breakBackups(controller)
        // Switching an app on is restore-shaped and goes ahead, even outside a restore.
        _ = try controller.allowance.setAllowed(true, bundleID: "com.example.a", temporary: true)
        #expect(preferences.writeCount == 1)

        #expect(throws: (any Error).self) { try controller.allowance.setAllowed(false, bundleID: "com.example.b") }
        #expect(throws: (any Error).self) { try controller.allowance.forget(bundleID: "com.example.b", isRunning: false) }
        // Undoing the reveal switches com.example.a off again: no copy, so no write; it stays journaled, skipped.
        let report = controller.restore(scope: .trackedOnly)
        #expect(report.failures.isEmpty)
        #expect(report.tracked?.noCopyKept == true)
        #expect(report.tracked?.skipped.map(\.key) == ["com.example.a"])
        // Round 4, 7: rebrabctl-mechanism says it's kept in the journal, not dropped.
        #expect(report.tracked?.keptInJournal == ["com.example.a"])
        #expect(preferences.writeCount == 1)
        let now = try TrackedApplications(plist: preferences.externalRead(TrackedApplications.preferenceKey, in: container))
        #expect(now.isAllowed(bundleID: "com.example.b") == true)
        #expect(Set(try controller.journal.load().tracked.keys) == ["com.example.a"])
    }

    /// Council round 3 on #33, 9: with no copy, a restore that would switch one app on and another off switches the
    /// first on and keeps the second journaled, so undoing hides is never blocked.
    @Test func aMixedRestoreWithoutACopySwitchesOnOnly() throws {
        let (controller, preferences, directory) = try make(["com.example.a": true, "com.example.c": false])
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try controller.allowance.setAllowed(false, bundleID: "com.example.a")
        _ = try controller.allowance.setAllowed(true, bundleID: "com.example.c", temporary: true)
        try breakBackups(controller)
        let report = controller.restore(scope: .trackedOnly)
        #expect(report.failures.isEmpty)
        #expect(report.tracked?.replayed.map(\.key) == ["com.example.a"])
        #expect(report.tracked?.noCopyKept == true)
        let now = try TrackedApplications(plist: preferences.externalRead(TrackedApplications.preferenceKey, in: container))
        #expect(now.isAllowed(bundleID: "com.example.a") == true)
        #expect(now.isAllowed(bundleID: "com.example.c") == true, "not switched off without a copy")
        #expect(Set(try controller.journal.load().tracked.keys) == ["com.example.c"])
        #expect(report.tracked?.keptInJournal == ["com.example.c"])
    }

    @Test func onlySwitchingOnIsDecidedFromTheChange() throws {
        let before = list(["com.example.a": false, "com.example.b": true])
        var on = before
        try on.setAllowed(true, bundleID: "com.example.a")
        #expect(before.onlySwitchesOn(to: on))
        #expect(before.onlySwitchesOn(to: before))
        var off = on
        try off.setAllowed(false, bundleID: "com.example.b")
        #expect(!before.onlySwitchesOn(to: off), "one app on and another off is not restore-only")
        var forgotten = before
        forgotten.pairs.removeLast()
        #expect(!before.onlySwitchesOn(to: forgotten))
        var otherField = on
        otherField.pairs[0].value = .dictionary(["isAllowed": .bool(true), "extra": .integer(1)])
        #expect(!before.onlySwitchesOn(to: otherField), "a change to any other field is not restore-only")
        var reshaped = before
        reshaped.isWrapped.toggle()
        #expect(!before.onlySwitchesOn(to: reshaped))
    }

    @Test func onlyTheNewestTenOfItsOwnCopiesAreKept() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mbc-backups-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ControlCenterListBackups(directory: directory)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var written: [URL] = []
        for second in 0 ..< 12 {
            try written.append(store.save(.array([]), now: start + TimeInterval(second)))
        }
        try Data("keep".utf8).write(to: directory.appendingPathComponent("notes.plist"))
        try Data("keep".utf8).write(to: directory.appendingPathComponent("trackedApplications-notes.txt"))
        try written.append(store.save(.array([]), now: start))
        let names = Set(store.list().map(\.lastPathComponent))
        #expect(names.count == ControlCenterListBackups.keep)
        #expect(names.contains(written[12].lastPathComponent), "the copy just written stays, however old its name")
        #expect(names.isSuperset(of: written[4 ..< 12].map(\.lastPathComponent)))
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("notes.plist").path))
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("trackedApplications-notes.txt").path))
    }

    @Test func copiesTakenAtTheSameInstantDoNotCollide() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mbc-backups-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ControlCenterListBackups(directory: directory)
        let now = Date()
        let first = try store.save(.array([.integer(1)]), now: now)
        let second = try store.save(.array([.integer(2)]), now: now)
        #expect(first != second)
        #expect(store.list().count == 2)
    }

    @Test func aSelectiveRestoreSwitchesOnlyTheChosenAppsBackOn() throws {
        let (controller, preferences, directory) = try make(["com.example.a": true, "com.example.b": true, "com.example.c": false])
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try controller.allowance.setAllowed(false, bundleID: "com.example.a")
        _ = try controller.allowance.setAllowed(false, bundleID: "com.example.b")
        // A reveal Rebrab made of an app that was off: restoring it would switch it off.
        _ = try controller.allowance.setAllowed(true, bundleID: "com.example.c", temporary: true)

        let report = controller.restore(scope: .trackedOnly, only: ["com.example.a", "com.example.c"])
        #expect(report.failures.isEmpty)
        #expect(report.tracked?.replayed.map(\.key) == ["com.example.a"])
        #expect(report.tracked?.skipped.map(\.key) == ["com.example.c"])
        let now = try TrackedApplications(plist: preferences.externalRead(TrackedApplications.preferenceKey, in: container))
        #expect(now.isAllowed(bundleID: "com.example.a") == true)
        #expect(now.isAllowed(bundleID: "com.example.b") == false, "not chosen: left off")
        #expect(now.isAllowed(bundleID: "com.example.c") == true, "never switched from on to off")
        #expect(Set(try controller.journal.load().tracked.keys) == ["com.example.b", "com.example.c"])
        #expect(report.tracked?.keptInJournal == ["com.example.c"])
    }

    @Test func anAppMissingFromTheListKeepsItsEntry() throws {
        let (controller, preferences, directory) = try make(["com.example.a": true, "com.example.b": true])
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try controller.allowance.setAllowed(false, bundleID: "com.example.a")
        // macOS forgets the app meanwhile: it has no switch to verify until it appears again.
        preferences.externalWrite(try list(["com.example.b": true]).plist(), forKey: TrackedApplications.preferenceKey, in: container)
        let report = controller.restore(scope: .trackedOnly)
        #expect(report.failures.isEmpty)
        #expect(report.tracked?.skipped.map(\.key) == ["com.example.a"])
        #expect(report.tracked?.keptInJournal == ["com.example.a"])
        #expect(try controller.journal.load().tracked["com.example.a"]?.lastWritten == .bool(false))
    }
}

/// The journal file: only a plain file of a version some build wrote is read.
@Suite struct JournalFileTests {
    func store() -> (JournalStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("journal-file-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (JournalStore(url: directory.appendingPathComponent("journal.json"), lock: testLock), directory)
    }

    func isQuarantined(_ error: JournalError?) -> Bool {
        if case .quarantined? = error { return true }
        return false
    }

    @Test func aVersionBelowOneIsSetAside() throws {
        let (store, directory) = store()
        defer { try? FileManager.default.removeItem(at: directory) }
        var journal = Journal()
        journal.recordTrackedWrite(bundleID: "com.example.a", previous: true, written: false)
        journal.version = 0
        try JSONEncoder.journal.encode(journal).write(to: store.url)
        #expect(isQuarantined(#expect(throws: JournalError.self) { try store.load() }))
        #expect(store.pendingQuarantines().count == 1)
        #expect(!FileManager.default.fileExists(atPath: store.url.path))
    }

    @Test func aSymbolicLinkIsNeverFollowed() throws {
        let (store, directory) = store()
        defer { try? FileManager.default.removeItem(at: directory) }
        var journal = Journal()
        journal.recordTrackedWrite(bundleID: "com.example.a", previous: true, written: false)
        let elsewhere = directory.appendingPathComponent("elsewhere.json")
        try JSONEncoder.journal.encode(journal).write(to: elsewhere)
        try FileManager.default.createSymbolicLink(at: store.url, withDestinationURL: elsewhere)
        #expect(isQuarantined(#expect(throws: JournalError.self) { try store.load() }))
        #expect(FileManager.default.fileExists(atPath: elsewhere.path), "the file it pointed at is left alone")

        try store.acknowledgeQuarantine()
        try FileManager.default.createSymbolicLink(at: store.url, withDestinationURL: directory.appendingPathComponent("missing.json"))
        #expect(isQuarantined(#expect(throws: JournalError.self) { try store.load() }), "a dangling link isn't an empty journal")
    }

    @Test func aPeekReadsWithoutSettingAnythingAside() throws {
        let (store, directory) = store()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(store.peek() == Journal(), "no file is an empty journal")
        let absent = store.fileSignature()
        try store.update { $0.recordTrackedWrite(bundleID: "com.example.a", previous: true, written: false) }
        #expect(store.peek()?.perAppHidden == ["com.example.a"])
        let saved = store.fileSignature()
        #expect(saved != absent)
        try store.update { $0.recordTrackedWrite(bundleID: "com.example.b", previous: true, written: false) }
        #expect(store.fileSignature() != saved, "every save renames a new file in")

        try Data(#"{"version": 99}"#.utf8).write(to: store.url)
        #expect(store.peek() == nil, "a newer build's journal")
        try Data("{".utf8).write(to: store.url)
        #expect(store.peek() == nil)
        #expect(store.pendingQuarantines().isEmpty, "only a locked load sets a damaged file aside")
        #expect(FileManager.default.fileExists(atPath: store.url.path))
    }

    @Test func aCurrentJournalStillReads() throws {
        let (store, directory) = store()
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.update { $0.recordTrackedWrite(bundleID: "com.example.a", previous: true, written: false) }
        #expect(try store.load().perAppHidden == ["com.example.a"])
    }
}
