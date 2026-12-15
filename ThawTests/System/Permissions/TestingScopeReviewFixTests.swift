//
//  TestingScopeReviewFixTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import MenuBarControl
@_spi(Testing) import MenuBarControlCore
import Testing
@testable import Thaw

/// What a Debug write scope must not cost or demand when nothing is the scoped copy's: no journal read without a scope,
/// no grant for entries that aren't its own, and an executable-name scope that still resolves a fixture that has quit.
@MainActor
@Suite("A Debug write scope costs and demands nothing for entries that aren't its own", .serialized, .scratchDefaults)
struct TestingScopeReviewFixTests {
    /// A bar that draws only the Clock, enough for a controller to be built over.
    private struct ClockOnlyBar: BarReading {
        func snapshot() throws -> MenuBarSnapshot {
            MenuBarSnapshot(agentPID: 1, barFrame: nil, items: [
                DrawnItem(kind: .systemItem, frame: CGRect(x: 1557, y: 0, width: 151, height: 24), ownerPID: 1, identifier: "com.apple.menuextra.clock"),
            ])
        }

        func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot { try snapshot() }
    }

    @Test("Without a scope the owner scope is answered with no read of the journal, and under one it reads it")
    func unscopedOwnerScopeTakesNoLock() throws {
        let fixture = try TestingScopeRig()
        defer { fixture.cleanUp() }
        let mechanism = fixture.rig.makeMechanism()
        let lock = mechanism.control.journal.lock

        let before = lock.acquisitionCount
        #expect(mechanism.journaledOwnerScope == .unrestricted)
        #expect(lock.acquisitionCount == before, "no scope: nothing to resolve, so the lock isn't taken for a read")

        let scoped = TestingWriteScope.$locations.withValue(fixture.scope) { mechanism.journaledOwnerScope }
        #expect(scoped == TestingOwnerScope(allowedBundleIDs: fixture.scope), "the control: a scope does read the journal")
        #expect(lock.acquisitionCount > before)
    }

    /// A tracked journal with one hidden app, a controller that requires grants and holds none.
    private func ungrantedControl(hiding bundleID: String) throws -> (control: MenuBarController, directory: URL) {
        let directory = FileManager.default.temporaryDirectory.appending(path: "TestingScopeReview-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let preferences = InMemoryPreferences([
            .menuBar(home: "/nonexistent"): [PositionTable.preferenceKey: .dictionary(["module:Clock": .real(0)])],
            .controlCenter(home: "/nonexistent"): [TrackedApplications.preferenceKey: try TrackedApplications(pairs: []).plist()],
        ])
        let control = MenuBarController(
            stateDirectory: directory, preferences: preferences, home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")), reader: ClockOnlyBar()
        )
        try control.journal.update {
            $0.beginTrackedWrite(bundleID: bundleID, previous: true, intended: false)
            $0.verifyTrackedValue(bundleID: bundleID, value: false, resolve: false)
        }
        return (control, directory)
    }

    @Test("A scoped restore with no journaled app in scope asks for no tracked grant; with one it does")
    func scopedRestoreWithNothingInScopeAsksForNoGrant() throws {
        let (control, directory) = try ungrantedControl(hiding: "com.example.real")
        defer { try? FileManager.default.removeItem(at: directory) }

        let none = MenuBarMechanism.scopedRestore(
            control, scope: .trackedOnly, only: nil, ownerScope: TestingOwnerScope(allowedBundleIDs: [])
        )
        #expect(none.failures.isEmpty, "\(none.failures)")
        #expect(try control.journal.load().tracked["com.example.real"] != nil, "the real app's entry is kept")

        let some = MenuBarMechanism.scopedRestore(
            control, scope: .trackedOnly, only: nil, ownerScope: TestingOwnerScope(allowedBundleIDs: ["com.example.real"])
        )
        #expect(!some.failures.isEmpty, "the control: an app in scope does need the grant")
    }

    @Test("Replay with only entries outside the scope reports no missing grant; unscoped, the same journal does")
    func replayWithNothingInScopeAsksForNoGrant() async throws {
        let fixture = try TestingScopeRig()
        defer { fixture.cleanUp() }
        let mechanism = fixture.rig.makeMechanism()
        mechanism.noteAccessLapsed(.tracked)
        try mechanism.control.journal.update { $0.removeTracked(keys: [fixture.inside]) }
        try fixture.setList([fixture.outside: false])

        await TestingWriteScope.$locations.withValue(fixture.scope) {
            _ = await mechanism.reserveLeftoverReplay(keeping: { [] })?.value
        }
        #expect(mechanism.leftoverReplay.failure == nil, "nothing in scope is owed, so no grant is asked for")
        #expect(mechanism.hidingProblem == nil)

        _ = await mechanism.reserveLeftoverReplay(keeping: { [] })?.value
        #expect(mechanism.leftoverReplay.failure == MenuBarMechanism.trackedGrantMissing, "the control: unscoped, the entry needs the grant")
    }

    @Test("A Standard-mode replay under a scope restores the fixture and leaves the real app's hide")
    func standardModeReplayUnderAScope() async throws {
        let fixture = try TestingScopeRig(mode: .standard)
        defer { fixture.cleanUp() }
        let mechanism = fixture.rig.makeMechanism()
        let before = try #require(try fixture.entry(mechanism, fixture.outside))

        await TestingWriteScope.$locations.withValue(fixture.scope) {
            _ = await mechanism.reserveLeftoverReplay(keeping: { [] })?.value
        }

        #expect(try fixture.isAllowed(fixture.inside) == true)
        #expect(try fixture.isAllowed(fixture.outside) == false)
        #expect(try fixture.entry(mechanism, fixture.outside) == before)
    }

    @Test("The apps a scope keeps out are those it doesn't allow, not those a selected restore didn't name")
    func leftAloneCount() {
        let journaled = ["a", "b", "c"]
        #expect(TestingWriteScope.leftAloneCount(journaled: journaled, allowed: ["a", "b"]) == 1)
        #expect(TestingWriteScope.leftAloneCount(journaled: journaled, allowed: []) == 3)
        #expect(TestingWriteScope.leftAloneCount(journaled: journaled, allowed: ["a", "b", "c"]) == 0)
    }

    @Test("An executable name in a scope resolves for an app that isn't running, through LaunchServices")
    func executableNameOfAnAppThatIsNotRunning() throws {
        let bundleID = "com.apple.TextEdit"
        try #require(NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil, "TextEdit is installed")
        #expect(TestingWriteScope.runningExecutableName(bundleID) == "TextEdit")
        #expect(TestingWriteScope.runningExecutableName("com.example.not-installed-anywhere") == nil)
    }
}
