//
//  SwitchStateTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControl
import MenuBarControlCore
import Testing
@testable import Thaw

/// Control Center's app list in memory, and a mechanism over it that never touches the live system.
@MainActor
enum SwitchFixtures {
    static let home = "/nonexistent"

    static func tracked(_ allowed: [String: Bool]) throws -> TrackedApplications {
        try TrackedApplications(plist: TrackedApplications(pairs: allowed.sorted { $0.key < $1.key }.map { bundleID, isAllowed in
            TrackedApplications.Pair(
                key: .dictionary(["bundle": .dictionary(["_0": .string(bundleID)])]),
                value: .dictionary(["isAllowed": .bool(isAllowed)])
            )
        }).plist())
    }

    static func make(
        _ allowed: [String: Bool],
        preferences custom: (any PreferenceStore)? = nil
    ) throws -> (MenuBarMechanism, InMemoryPreferences, URL) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "SwitchStateTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let preferences = try InMemoryPreferences([.controlCenter(home: home): [TrackedApplications.preferenceKey: tracked(allowed).plist()]])
        let control = MenuBarController(
            stateDirectory: directory,
            preferences: custom ?? preferences,
            home: home,
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")),
            requiresGrants: false
        )
        return (MenuBarMechanism(testing: control), preferences, directory)
    }

    static func isAllowed(_ bundleID: String, in preferences: InMemoryPreferences) -> Bool? {
        let value = preferences.externalRead(TrackedApplications.preferenceKey, in: .controlCenter(home: home))
        return (try? TrackedApplications(plist: value))?.isAllowed(bundleID: bundleID)
    }
}

/// PR #33 council round 1, items 6, 8, 9 and 14: what counts as switched off by Rebrab, the recovery screen
/// over Rebrab's journal, the switch reads and their watch, and the checklist.
@MainActor
@Suite(.serialized)
struct SwitchStateTests {
    // MARK: What counts as Rebrab's (item 6)

    @Test("Only Rebrab's own hides count: a Present's reveal, an entry that started off and one without writes don't")
    func readingCountsOnlyValidHides() throws {
        let tracked = try SwitchFixtures.tracked([
            "com.example.hidden": false, "com.example.present": false, "com.example.wasOff": false,
            "com.example.empty": false, "com.example.user": false, "com.example.on": true,
        ])
        var journal = Journal()
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        journal.recordTrackedWrite(bundleID: "com.example.hidden", previous: true, written: false, at: at)
        journal.recordTrackedWrite(bundleID: "com.example.present", previous: true, written: false)
        journal.recordTrackedWrite(bundleID: "com.example.present", previous: false, written: true, temporary: true)
        journal.recordTrackedWrite(bundleID: "com.example.wasOff", previous: false, written: false)
        journal.tracked["com.example.empty"] = try JSONDecoder().decode(JournalEntry.self, from: Data(#"{"writes": []}"#.utf8))

        let reading = MenuBarAllowState.reading(of: tracked, journal: journal)
        #expect(reading.switchedOffByRebrab == ["com.example.hidden"])
        #expect(reading.switchedOffInSystemSettings == [
            "com.example.present", "com.example.wasOff", "com.example.empty", "com.example.user",
        ])
        #expect(MenuBarAllowState.rebrabHides(in: journal) == ["com.example.hidden": at], "with when Rebrab switched it off")
    }

    @Test("The settings process's reading says only which apps are switched off")
    func mirroredReading() {
        let reading = MenuBarAllowState.reading(switchedOffInSystemSettings: ["com.example.a"])
        #expect(reading.switchedOffInSystemSettings == ["com.example.a"])
        #expect(reading.allowed["com.example.b"] == nil, "an app not named can't be told")
    }

    // MARK: Reads through the mechanism (item 8)

    @Test("A read uses the mechanism's cached record, which a journal change refreshes")
    func liveReadUsesTheCachedRecord() throws {
        let (mechanism, _, directory) = try SwitchFixtures.make(["com.example.a": true, "com.example.user": false])
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(MenuBarAllowState.live(mechanism: mechanism)?.switchedOffInSystemSettings == ["com.example.user"])

        // Written outside the mechanism (another build, rebrabctl-mechanism): the journal file changed, so the
        // next read reads it again, without the lock.
        _ = try mechanism.control.allowance.setAllowed(false, bundleID: "com.example.a")
        #expect(mechanism.journaledHides == ["com.example.a"])
        #expect(MenuBarAllowState.live(mechanism: mechanism)?.switchedOffInSystemSettings == ["com.example.user"])

        mechanism.noteJournalChanged()
        #expect(mechanism.journaledHides == ["com.example.a"])

        // Undone outside the mechanism: the journal file goes, and the cache follows.
        _ = mechanism.control.restore(scope: .trackedOnly)
        #expect(mechanism.journaledHides == [])
        #expect(MenuBarAllowState.live(mechanism: mechanism)?.switchedOffInSystemSettings == ["com.example.user"])
    }

    @Test("A damaged journal written outside the mechanism reads as unknown, and the read sets nothing aside")
    func peekedDamagedJournalIsUnknown() throws {
        let (mechanism, _, directory) = try SwitchFixtures.make(["com.example.a": true])
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try mechanism.control.allowance.setAllowed(false, bundleID: "com.example.a")
        #expect(mechanism.journaledHides == ["com.example.a"])
        // Only a locked load may move a damaged journal aside; the lock-free read just reports it unknown.
        let url = mechanism.control.journal.url
        try Data("{".utf8).write(to: url)
        #expect(mechanism.journaledHides == nil)
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(mechanism.control.journal.pendingQuarantines().isEmpty)
    }

    @Test("A refused read is recorded as a lapse, and nothing is told after it")
    func refusedReadLapses() throws {
        struct Refusing: PreferenceStore {
            func read(_: String, in container: PreferenceContainer) throws -> PlistValue? {
                throw PreferenceError.accessDenied(path: container.plistPath)
            }

            func write(_: PlistValue?, forKey _: String, in container: PreferenceContainer) throws {
                throw PreferenceError.accessDenied(path: container.plistPath)
            }
        }
        let (mechanism, _, directory) = try SwitchFixtures.make([:], preferences: Refusing())
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(MenuBarAllowState.live(mechanism: mechanism) == nil)
        #expect(mechanism.lapsedGrants == [.tracked])
        #expect(!mechanism.grantState(.tracked).isUsableForWrites)
    }

    @Test("An unreadable journal tells nothing, rather than counting every switched-off app as the user's")
    func unreadableJournalTellsNothing() throws {
        let (mechanism, _, directory) = try SwitchFixtures.make(["com.example.a": false])
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("not json".utf8).write(to: mechanism.control.journal.url)
        #expect(MenuBarAllowState.live(mechanism: mechanism) == nil)
    }

    // MARK: The switch watch (item 14)

    /// Answers in turn, then keeps giving the last one.
    @MainActor
    private final class Answers {
        private var left: [Set<String>?]

        init(_ answers: [Set<String>?]) {
            left = answers
        }

        func next() -> Set<String>? {
            left.count > 1 ? left.removeFirst() : left.first ?? nil
        }
    }

    @Test("The watch answers at once, then only when the answer changes")
    func watchYieldsChanges() async {
        let answers = Answers([nil, nil, ["com.example.a"], ["com.example.a"], ["com.example.a", "com.example.b"]])
        let stream = SystemSwitchWatch.switchedOff(reading: answers.next, pause: { await Task.yield() })
        var seen: [Set<String>?] = []
        for await value in stream {
            seen.append(value)
            if seen.count == 3 { break }
        }
        #expect(seen == [nil, ["com.example.a"], ["com.example.a", "com.example.b"]])
    }

    @Test("Layout's names follow the running apps switched off, and none while it can't be told")
    func watchNamesRunningApps() async {
        let answers = Answers([nil, ["com.example.a", "com.example.gone"]])
        let stream = SystemSwitchWatch.switchedOffNames(
            reading: answers.next,
            running: { [("com.example.a", "Alpha"), ("com.example.b", "Beta")] },
            pause: { await Task.yield() }
        )
        var seen: [[String]] = []
        for await names in stream {
            seen.append(names)
            if seen.count == 2 { break }
        }
        #expect(seen == [[], ["Alpha"]])
    }

    // MARK: Recovery over the journal (item 6)

    private func environment(_ mechanism: MenuBarMechanism) -> NativeVisibilityRecoveryModel.Environment {
        NativeVisibilityRecoveryModel.rebrabEnvironment(
            mechanism: mechanism,
            isRequested: { true },
            conflictingApplications: { [] },
            disableNativeHiding: { /* No live setting in a test. */ }
        )
    }

    @Test("Recovery lists Rebrab's hides with their dates, all selected, and switches back on only the selected")
    func recoveryReplaysOnlyTheSelected() async throws {
        let (mechanism, preferences, directory) = try SwitchFixtures.make([
            "com.example.a": true, "com.example.b": true, "com.example.user": false, "com.example.present": false,
        ])
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try mechanism.control.allowance.setAllowed(false, bundleID: "com.example.a")
        _ = try mechanism.control.allowance.setAllowed(false, bundleID: "com.example.b")
        _ = try mechanism.control.allowance.setAllowed(true, bundleID: "com.example.present", temporary: true)
        let model = NativeVisibilityRecoveryModel(environment: environment(mechanism))
        await model.load()
        #expect(model.recorded.map(\.id) == ["com.example.a", "com.example.b"])
        #expect(model.recorded.allSatisfy { $0.switchedOffAt != nil })
        #expect(model.selectedBundleIDs == ["com.example.a", "com.example.b"])
        #expect(model.candidates.map(\.id) == ["com.example.user"])

        model.selectedBundleIDs = ["com.example.a", "com.example.user", "com.example.present"]
        await model.restore()
        #expect(model.errorMessage == nil)
        #expect(model.successMessage != nil)
        #expect(SwitchFixtures.isAllowed("com.example.a", in: preferences) == true)
        #expect(SwitchFixtures.isAllowed("com.example.b", in: preferences) == false, "not selected: left off")
        #expect(SwitchFixtures.isAllowed("com.example.user", in: preferences) == false, "the user's own switch is left alone")
        #expect(SwitchFixtures.isAllowed("com.example.present", in: preferences) == true, "nothing goes from on to off")
        #expect(model.recorded.map(\.id) == ["com.example.b"])
        let copies = ControlCenterListBackups(directory: ControlCenterListBackups.directory(in: mechanism.control.stateDirectory)).list()
        #expect(copies.count == 4, "a copy before each of the three writes and before the restore")
    }

    @Test("A restore asked to switch an app off refuses and says so")
    func recoveryNeverSwitchesOff() async throws {
        let (mechanism, preferences, directory) = try SwitchFixtures.make(["com.example.present": false])
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = try mechanism.control.allowance.setAllowed(true, bundleID: "com.example.present", temporary: true)
        let result = try await environment(mechanism).restore(["com.example.present"])
        #expect(result.turnedOn.isEmpty)
        #expect(result.skipped.keys.sorted() == ["com.example.present"])
        #expect(SwitchFixtures.isAllowed("com.example.present", in: preferences) == true)
        #expect(try mechanism.control.journal.load().tracked["com.example.present"] != nil, "its record is kept")
    }

    @Test("A quarantined journal shows the unreadable flow, and setting it aside acknowledges it")
    func quarantinedJournal() async throws {
        let (mechanism, _, directory) = try SwitchFixtures.make(["com.example.a": false])
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("not json".utf8).write(to: mechanism.control.journal.url)
        let model = NativeVisibilityRecoveryModel(environment: environment(mechanism))
        await model.load()
        #expect(model.recordIsUnreadable)
        #expect(model.errorMessage == nil)
        #expect(!model.hasLoaded)

        model.setAsideUnreadableRecords()
        #expect(!model.recordIsUnreadable)
        #expect(model.setAsideLocations.count == 1)
        #expect(model.setAsideLocations.first?.lastPathComponent.hasSuffix(".acknowledged.json") == true)
        #expect(mechanism.control.journal.pendingQuarantines().isEmpty)
        #expect(model.hasLoaded)
        #expect(model.recorded.isEmpty, "with the record set aside nothing is Rebrab's to switch back on")
        #expect(model.candidates.map(\.id) == ["com.example.a"])
    }

    @Test("A journal from a newer build shows the unreadable flow and is left alone")
    func newerJournal() async throws {
        let (mechanism, _, directory) = try SwitchFixtures.make(["com.example.a": false])
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data(#"{"version": 99}"#.utf8).write(to: mechanism.control.journal.url)
        let model = NativeVisibilityRecoveryModel(environment: environment(mechanism))
        await model.load()
        #expect(model.recordIsUnreadable)

        model.setAsideUnreadableRecords()
        #expect(model.recordIsUnreadable)
        #expect(model.errorMessage == NativeVisibilityRecoveryModel.RecoveryError.newerRecord.errorDescription)
        #expect(FileManager.default.fileExists(atPath: mechanism.control.journal.url.path))
    }

    @Test("The Control Center grant is asked for only while the journal has hides (ONB-005)")
    func grantIsAskedOnlyWhenNeeded() {
        var asked = 0
        let ask = { asked += 1; return true }
        #expect(NativeVisibilityRecoveryModel.access(hasGrant: true, hasHides: true, ask: ask) == .granted)
        #expect(NativeVisibilityRecoveryModel.access(hasGrant: false, hasHides: false, ask: ask) == .notNeeded)
        #expect(asked == 0)
        #expect(NativeVisibilityRecoveryModel.access(hasGrant: false, hasHides: true, ask: ask) == .granted)
        #expect(NativeVisibilityRecoveryModel.access(hasGrant: false, hasHides: true) { false } == .refused)
        #expect(asked == 1)
    }

    @Test("A restore's report names what is on now and why each other selected app isn't")
    func restoreResult() {
        let result = NativeVisibilityRecoveryModel.result(
            selected: ["com.example.a", "com.example.on", "com.example.gone", "com.example.unknown"],
            switchedOn: ["com.example.a", "com.example.on", "com.example.notSelected"],
            skipped: [("com.example.gone", "no longer in trackedApplications")]
        )
        #expect(result.turnedOn == ["com.example.a", "com.example.on"])
        #expect(result.skipped["com.example.gone"] == "no longer in trackedApplications")
        #expect(result.skipped["com.example.unknown"] != nil)
        #expect(NativeVisibilityRecoveryModel.result(selected: ["com.example.a"], outcome: nil).skipped.keys.sorted() == ["com.example.a"])
    }

    @Test("A selective restore keeps every app it skipped among the hidden ones")
    func selectiveRestoreKeepsSkippedHides() {
        let hidden: Set<String> = ["com.example.a", "com.example.b", "com.example.off", "com.example.other"]
        let outcome = AppAllowanceStore.RestoreOutcome(
            replayed: [.init(key: "com.example.a", value: .bool(true))],
            skipped: [.init(key: "com.example.off", reason: "restoring it would switch the app off")],
            alreadyRestored: ["com.example.b"]
        )
        let selected: Set<String> = ["com.example.a", "com.example.b", "com.example.off"]
        #expect(MenuBarMechanism.stillHidden(hidden, after: outcome, selected: selected) == ["com.example.off", "com.example.other"])
        #expect(MenuBarMechanism.stillHidden(hidden, after: nil, selected: selected) == hidden, "a failed restore switched nothing on")
        #expect(MenuBarMechanism.stillHidden(hidden, after: outcome, selected: nil).isEmpty)
    }

    @Test("Only a quarantined or newer journal counts as an unreadable record")
    func unreadableRecordErrors() {
        #expect(NativeVisibilityRecoveryLaunch.isUnreadableRecord(JournalError.quarantined(path: "/tmp/journal.corrupt-1.json")))
        #expect(NativeVisibilityRecoveryLaunch.isUnreadableRecord(JournalError.newerVersion(99)))
        #expect(!NativeVisibilityRecoveryLaunch.isUnreadableRecord(CocoaError(.fileReadCorruptFile)))
    }

    // MARK: The checklist (item 9)

    private func app(_ bundleID: String, path: String, hasItems: Bool = true, updated: Bool = true) -> MacOSChecklist.App {
        let launched = Date(timeIntervalSince1970: 1000)
        return MacOSChecklist.App(
            bundleID: bundleID, name: bundleID, bundlePath: path, launchDate: launched,
            bundleModified: updated ? launched + 60 : launched, hasItems: hasItems
        )
    }

    @Test("The checklist leaves out Apple's apps and Rebrab's own bundles")
    func checklistLeavesOutAppleAndRebrab() {
        let apps = [
            app("com.apple.controlcenter", path: "/System/Library/CoreServices/ControlCenter.app"),
            app("com.apple.Safari", path: "/Applications/Safari.app"),
            app("com.example.systemish", path: "/System/Applications/Thing.app"),
            app("com.amanthanvi.rebrab.dev", path: "/Users/x/Build/Rebrab Dev.app"),
            app("com.amanthanvi.rebrab-test", path: "/tmp/Rebrab Test.app"),
            app("com.example.fork.helper", path: "/tmp/Helper.app"),
            app("com.example.real", path: "/Users/x/Downloads/Real.app"),
        ]
        let findings = Dictionary(uniqueKeysWithValues: MacOSChecklist.findings(
            rebrabPath: "/Applications/Rebrab.app", apps: apps, itemsKnown: true,
            switchedOff: Set(apps.map(\.bundleID)), ownBundleID: "com.example.fork"
        ).map { ($0.check, $0) })
        #expect(findings[.appsOutsideApplications]?.apps == ["com.example.real"])
        #expect(findings[.updatedSinceLaunch]?.apps == ["com.example.real"])
        #expect(findings[.switchedOffInSystemSettings]?.apps == ["com.example.real"])
    }

    @Test("The compatibility notice waits for inventory and respects other owners and macOS switches")
    func compatibilityNotice() {
        let flux = app("org.herf.Flux", path: "/Applications/Flux.app", hasItems: false)
        let main = app("com.bjango.istatmenus-setapp", path: "/Applications/iStat.app", hasItems: false)
        let helper = app("com.bjango.istatmenus-setapp.status", path: "/Applications/iStat.app")
        let unrelated = app("org.herf.Flux.Other", path: "/Applications/Other.app", hasItems: false)

        func advice(_ apps: [MacOSChecklist.App], ready: Bool = true, off: Set<String>? = nil) -> [String]? {
            MacOSChecklist.findings(
                rebrabPath: "/Applications/Rebrab.app", apps: apps, itemsKnown: ready, switchedOff: off
            ).first { $0.check == .missingLegacyItem }?.apps
        }

        #expect(advice([flux, main], ready: false) == nil)
        #expect(advice([unrelated]) == nil)
        #expect(advice([flux, main, flux]) == ["f.lux", "iStat Menus"])
        #expect(advice([flux, main, helper]) == ["f.lux"])
        #expect(advice([flux, main], off: [flux.bundleID, helper.bundleID]) == nil)
    }

    @Test("Before the menu bar's items arrive, the item checks are unknown, never green")
    func checklistWaitsForItems() {
        let findings = MacOSChecklist.findings(rebrabPath: "/Applications/Rebrab.app", apps: [], itemsKnown: false, switchedOff: [])
        let byCheck = Dictionary(uniqueKeysWithValues: findings.map { ($0.check, $0) })
        for check in [MacOSChecklist.Check.appsOutsideApplications, .updatedSinceLaunch] {
            #expect(byCheck[check]?.isKnown == false)
            #expect(byCheck[check]?.isOK == false)
        }
        #expect(byCheck[.switchedOffInSystemSettings]?.isOK == true)
    }

    @Test("'Updated while it ran' takes the latest of every date of each file")
    func latestChangeTakesEveryDate() {
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        let new = old + 600
        typealias Dates = MacOSChecklist.FileDates
        #expect(MacOSChecklist.latestChange([]) == nil)
        #expect(MacOSChecklist.latestChange([Dates(modified: nil, created: nil, attributesChanged: nil)]) == nil)
        #expect(MacOSChecklist.latestChange([Dates(modified: new, created: old, attributesChanged: old)]) == new)
        // An installer that keeps the archive's modification date: the file is still new.
        #expect(MacOSChecklist.latestChange([Dates(modified: old, created: new, attributesChanged: old)]) == new)
        #expect(MacOSChecklist.latestChange([Dates(modified: old, created: old, attributesChanged: new)]) == new)
        #expect(MacOSChecklist.latestChange([Dates(modified: old, created: nil, attributesChanged: nil),
                                             Dates(modified: nil, created: nil, attributesChanged: new)]) == new)
    }

    @Test("'Updated while it ran' reads the Info.plist's and the executable's dates, not the bundle folder's")
    func bundleModifiedReadsTheFiles() throws {
        let bundle = FileManager.default.temporaryDirectory.appending(path: "SwitchStateTests-\(UUID().uuidString).app")
        defer { try? FileManager.default.removeItem(at: bundle) }
        let contents = bundle.appending(path: "Contents")
        let plist = contents.appending(path: "Info.plist")
        let executable = contents.appending(path: "MacOS/App")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: plist)
        try Data().write(to: executable)
        let dates = { (url: URL) in try #require(MacOSChecklist.fileDates(url)) }
        let written = try #require(MacOSChecklist.latestChange([dates(plist), dates(executable)]))
        // Backdated modification dates, as an installer that keeps the archive's dates leaves them: the
        // attribute-change date still says when the files arrived.
        let archived = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: archived], ofItemAtPath: plist.path)
        try FileManager.default.setAttributes([.modificationDate: archived], ofItemAtPath: executable.path)
        #expect(try dates(executable).modified == archived)
        let found = try #require(MacOSChecklist.bundleModified(bundle: bundle, executable: executable))
        #expect(found >= written)
        #expect(found > archived)
        #expect(try MacOSChecklist.bundleModified(bundle: bundle, executable: nil) == MacOSChecklist.latestChange([dates(plist)]))
        // Something added beside Contents touches the folder, not the app.
        let before = try #require(MacOSChecklist.bundleModified(bundle: bundle, executable: executable))
        try Data().write(to: bundle.appending(path: "Icon\r"))
        #expect(MacOSChecklist.bundleModified(bundle: bundle, executable: executable) == before)
        #expect(MacOSChecklist.bundleModified(bundle: nil, executable: nil) == nil)
    }
}
