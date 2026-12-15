//
//  TestingScopeRestoreEntryPointTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import MenuBarControl
import MenuBarControlCore
import Testing
@testable import Thaw

/// Every way a restore starts, under a Debug write scope: the fixture's hide is undone, the real app's (another journaled app
/// outside the scope, in the journal every build shares) keeps its switch and its entry. And what the Restore leaves hidden is what
/// the journal still holds, not none.
@MainActor
@Suite("Restores under a Debug write scope", .serialized, .scratchDefaults)
struct TestingScopeRestoreEntryPointTests {
    private func assertOnlyTheFixtureRestored(
        _ fixture: TestingScopeRig, _ mechanism: MenuBarMechanism, before: JournalEntry, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        #expect(try fixture.isAllowed(fixture.inside) == true, "the fixture's hide is undone", sourceLocation: sourceLocation)
        #expect(try fixture.entry(mechanism, fixture.inside) == nil, sourceLocation: sourceLocation)
        #expect(try fixture.isAllowed(fixture.outside) == false, "the other app stays hidden", sourceLocation: sourceLocation)
        #expect(try fixture.entry(mechanism, fixture.outside) == before, "and its entry is as it was", sourceLocation: sourceLocation)
    }

    @Test("Restore Original Layout switches back on only the scoped app, and what is still hidden is the other")
    func restoreOriginalLayout() async throws {
        let fixture = try TestingScopeRig()
        defer { fixture.cleanUp() }
        let mechanism = fixture.rig.makeMechanism()
        mechanism.perAppHidden = [fixture.inside, fixture.outside]
        let before = try #require(try fixture.entry(mechanism, fixture.outside))

        let report = await TestingWriteScope.$locations.withValue(fixture.scope) { await mechanism.restoreOriginalLayout() }

        #expect(report.failures.isEmpty, "\(report.failures)")
        try assertOnlyTheFixtureRestored(fixture, mechanism, before: before)
        #expect(mechanism.perAppHidden == [fixture.outside], "not wiped to none while the other app is still switched off")
    }

    @Test("Unscoped, Restore Original Layout restores both and nothing is left hidden")
    func restoreOriginalLayoutWithoutAScope() async throws {
        let fixture = try TestingScopeRig()
        defer { fixture.cleanUp() }
        let mechanism = fixture.rig.makeMechanism()
        mechanism.perAppHidden = [fixture.inside, fixture.outside]

        let report = await mechanism.restoreOriginalLayout()

        #expect(report.failures.isEmpty)
        #expect(try fixture.isAllowed(fixture.inside) == true)
        #expect(try fixture.isAllowed(fixture.outside) == true)
        #expect(mechanism.perAppHidden.isEmpty)
    }

    @Test("The restore of every Per-app hide switches back on only the scoped app")
    func restorePerAppHidesOfEverything() async throws {
        let fixture = try TestingScopeRig()
        defer { fixture.cleanUp() }
        let mechanism = fixture.rig.makeMechanism()
        mechanism.perAppHidden = [fixture.inside, fixture.outside]
        let before = try #require(try fixture.entry(mechanism, fixture.outside))

        let report = await TestingWriteScope.$locations.withValue(fixture.scope) { await mechanism.restorePerAppHides() }

        #expect(report.failures.isEmpty, "\(report.failures)")
        try assertOnlyTheFixtureRestored(fixture, mechanism, before: before)
        #expect(mechanism.perAppHidden == [fixture.outside])
    }

    @Test("A selected restore naming the other app too refuses it, in words, and restores the scoped one")
    func restorePerAppHidesSelected() async throws {
        let fixture = try TestingScopeRig()
        defer { fixture.cleanUp() }
        let mechanism = fixture.rig.makeMechanism()
        mechanism.perAppHidden = [fixture.inside, fixture.outside]
        let before = try #require(try fixture.entry(mechanism, fixture.outside))

        let report = await TestingWriteScope.$locations.withValue(fixture.scope) {
            await mechanism.restorePerAppHides(only: [fixture.inside, fixture.outside])
        }

        try assertOnlyTheFixtureRestored(fixture, mechanism, before: before)
        #expect(report.failures.count == 1)
        #expect(report.failures.first?.contains(TestingWriteScope.refusal) == true)
    }

    @Test("The restore flag's own restore, which has no UI, switches back on only the scoped app")
    func restorePerAppHidesNow() throws {
        let fixture = try TestingScopeRig()
        defer { fixture.cleanUp() }
        let mechanism = fixture.rig.makeMechanism()
        let before = try #require(try fixture.entry(mechanism, fixture.outside))

        let report = TestingWriteScope.$locations.withValue(fixture.scope) { mechanism.restorePerAppHidesNow() }

        #expect(report.failures.isEmpty, "\(report.failures)")
        try assertOnlyTheFixtureRestored(fixture, mechanism, before: before)
    }

    @Test("A full restore under a scope doesn't touch the order table, and says so, so Restore and Quit stays")
    func tableIsRefusedUnderAScope() async throws {
        let fixture = try TestingScopeRig()
        defer { fixture.cleanUp() }
        let mechanism = fixture.rig.makeMechanism()
        let key = ItemKey("com.example.real:Item-0")
        try mechanism.control.journal.update {
            $0.recordTableWrite(before: PositionTable(raw: [key.rawValue: .real(1)]), changes: [PositionChange(key: key, from: 1, to: 2)])
        }
        let table = try mechanism.control.journal.load().table

        let report = await TestingWriteScope.$locations.withValue(fixture.scope) { await mechanism.restoreOriginalLayout() }

        #expect(report.failures == [TestingWriteScope.scopedTableRefusal])
        #expect(report.table == nil, "no table restore ran")
        #expect(try mechanism.control.journal.load().table == table, "the table journal is as it was")
        #expect(try fixture.isAllowed(fixture.inside) == true, "the scoped hide still came back")
    }

    /// A bar that draws only the Clock, as a drawn bar always does: enough for a restore to read it and write the order back.
    private struct ClockOnlyBar: BarReading {
        func snapshot() throws -> MenuBarSnapshot {
            MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [
                DrawnItem(kind: .systemItem, frame: CGRect(x: 1557, y: 0, width: 151, height: 24), ownerPID: 1, identifier: "com.apple.menuextra.clock"),
            ])
        }

        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot { try snapshot() }
    }

    /// A journal holding one order write to undo (item A moved from 50 to 100), on a bar that can be read.
    private func tableFixture() throws -> (control: MenuBarController, preferences: InMemoryPreferences, directory: URL, key: ItemKey) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "TestingScopeTable-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let key = ItemKey("status:com.example.real::A")
        let preferences = InMemoryPreferences([
            .menuBar(home: "/nonexistent"): [PositionTable.preferenceKey: .dictionary(["module:Clock": .real(0), key.rawValue: .real(100)])],
            .controlCenter(home: "/nonexistent"): [TrackedApplications.preferenceKey: try TrackedApplications(pairs: []).plist()],
        ])
        let control = MenuBarController(
            stateDirectory: directory, preferences: preferences, home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: ClockOnlyBar(), requiresGrants: false
        )
        try control.journal.update {
            $0.recordTableWrite(
                before: PositionTable(raw: ["module:Clock": .real(0), key.rawValue: .real(50)]), changes: [PositionChange(key: key, from: 50, to: 100)]
            )
        }
        return (control, preferences, directory, key)
    }

    private func tableValue(_ key: ItemKey, in preferences: InMemoryPreferences) -> Double? {
        preferences.externalRead(PositionTable.preferenceKey, in: .menuBar(home: "/nonexistent"))?.dictionaryValue?[key.rawValue]?.number
    }

    @Test("Under no scope, Restore and Quit puts the order table back and quits, as it always did")
    func unscopedRestoreAndQuitRestoresTheTable() async throws {
        let (control, preferences, directory, key) = try tableFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let suites = ScratchSuites(prefix: "TestingScopeRestoreEntryPointTests")
        let session = MenuBarControlSession(mechanism: MenuBarMechanism(testing: control, modeDefaults: suites.store()))
        var quit = false
        var shown: [[String]] = []
        session.terminate = { quit = true }
        session.presentRestoreFailure = { shown.append($0) }
        session.runningApplicationsForCoexistence = { [] }

        await session.restoreAndQuit()

        #expect(shown.isEmpty, "\(shown)")
        #expect(quit)
        #expect(tableValue(key, in: preferences) == 50, "the order is back")
        #expect(try control.journal.load().table.isEmpty)
    }

    @Test("Under a scope the same Restore and Quit leaves the table and stays running, with no alert to block a scripted session")
    func scopedRestoreAndQuitStays() async throws {
        let (control, preferences, directory, key) = try tableFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let suites = ScratchSuites(prefix: "TestingScopeRestoreEntryPointTests")
        let session = MenuBarControlSession(mechanism: MenuBarMechanism(testing: control, modeDefaults: suites.store()))
        var quit = false
        var shown: [[String]] = []
        session.terminate = { quit = true }
        session.presentRestoreFailure = { shown.append($0) }
        session.runningApplicationsForCoexistence = { [] }

        await TestingWriteScope.$locations.withValue(["com.example.fixture"]) { await session.restoreAndQuit() }

        #expect(!quit)
        #expect(shown.isEmpty, "a scoped copy logs why it stays and shows no modal: \(shown)")
        #expect(tableValue(key, in: preferences) == 100, "no order was written")
        #expect(try !control.journal.load().table.isEmpty, "and the journal is kept")
    }

    @Test("Under a scope, Restore and Quit with nothing but the scoped app's hide to undo does quit")
    func scopedRestoreAndQuitQuitsWithoutATable() async throws {
        let fixture = try TestingScopeRig()
        defer { fixture.cleanUp() }
        let mechanism = fixture.rig.makeMechanism()
        let before = try #require(try fixture.entry(mechanism, fixture.outside))
        let session = MenuBarControlSession(mechanism: mechanism)
        var quit = false
        session.terminate = { quit = true }
        session.presentRestoreFailure = { _ in }
        session.runningApplicationsForCoexistence = { [] }

        await TestingWriteScope.$locations.withValue(fixture.scope) { await session.restoreAndQuit() }

        #expect(quit)
        try assertOnlyTheFixtureRestored(fixture, mechanism, before: before)
    }

    @Test("An unscoped full restore with an empty journal still ends at none hidden")
    func emptyJournalRestoreEndsAtNone() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "TestingScopeEmpty-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let control = MenuBarController(
            stateDirectory: directory, preferences: InMemoryPreferences(), home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: ClockOnlyBar(), requiresGrants: false
        )
        let suites = ScratchSuites(prefix: "TestingScopeRestoreEntryPointTests")
        let mechanism = MenuBarMechanism(testing: control, modeDefaults: suites.store())
        mechanism.perAppHidden = ["com.example.stale"]

        let report = await mechanism.restoreOriginalLayout()

        #expect(report.failures.isEmpty, "\(report.failures)")
        #expect(mechanism.perAppHidden.isEmpty, "nothing journaled, nothing hidden, as before")
    }

    @Test("The restore flag doesn't hand the restore to a running instance under a scope, and does without one")
    func restoreFlagForward() throws {
        let running = NSRunningApplication.current
        #expect(RestoreFlag.instanceToForwardTo(own: "com.example.own", isRestricted: true, find: { _ in running }) == nil)
        #expect(RestoreFlag.instanceToForwardTo(own: "com.example.own", isRestricted: false, find: { _ in running }) === running)
    }

    @Test("A restore of everything leaves what the journal holds, never none when it failed or can't be read")
    func stillHiddenAfterAFullRestore() {
        let hidden: Set<String> = ["com.example.a", "com.example.b"]
        let outcome = AppAllowanceStore.RestoreOutcome(replayed: [], skipped: [])
        #expect(MenuBarMechanism.stillHidden(hidden, after: outcome, selected: nil, journalHidden: ["com.example.b"]) == ["com.example.b"])
        #expect(MenuBarMechanism.stillHidden(hidden, after: nil, selected: nil, journalHidden: hidden) == hidden, "a failed restore")
        #expect(MenuBarMechanism.stillHidden(hidden, after: nil, selected: nil, journalHidden: nil) == hidden, "a restore that failed with no journal to read")
        #expect(MenuBarMechanism.stillHidden(hidden, after: outcome, selected: nil, journalHidden: nil).isEmpty, "a completed restore with none left")
    }

    @Test("The owners a scope allows: by bundle ID or executable name, none for an app it doesn't name, all without a scope")
    func resolveAllowedOwners() {
        let names = ["com.example.named": "Fixture", "com.example.other": "Other"]
        let scoped = TestingWriteScope.resolveAllowedOwners(
            for: ["com.example.a", "com.example.named", "com.example.other"], scope: ["com.example.a", "Fixture"], executableName: { names[$0] }
        )
        #expect(scoped.allowedBundleIDs == ["com.example.a", "com.example.named"])
        #expect(scoped.allows("com.example.a"))
        #expect(!scoped.allows("com.example.other"))
        #expect(!scoped.allows("com.example.unknown"), "an app that wasn't resolved is left alone")
        let open = TestingWriteScope.resolveAllowedOwners(for: ["com.example.a"], scope: nil, executableName: { _ in nil })
        #expect(open == .unrestricted)
        #expect(open.allows("com.example.anything"))
    }
}
