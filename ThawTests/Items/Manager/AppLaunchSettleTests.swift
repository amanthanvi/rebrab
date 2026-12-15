//
//  AppLaunchSettleTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarControl
import Testing
@testable import Thaw

/// Which app launches hold the move pass until their item re-pairs. Each launch is weighed as it
/// arrives, so a tracked relaunch followed within the second by another app still settles the bar.
@Suite("App launch settle")
struct AppLaunchSettleTests {
    private static let known: Set<String> = ["com.example.tracked:Item-0", "com.example.other-tracked:Clock"]

    @Test("A relaunch of an app Rebrab tracks an item for settles on its bundle ID")
    func trackedAppSettles() {
        #expect(MenuBarItemManager.launchSettle(bundleID: "com.example.tracked", knownIdentifiers: Self.known, concealedBundleIDs: [])
            == .appLaunched(bundleID: "com.example.tracked"))
    }

    @Test("An app with no tracked item, or with no bundle ID, starts no settle")
    func untrackedAppDoesNotSettle() {
        #expect(MenuBarItemManager.launchSettle(bundleID: "com.example.unrelated", knownIdentifiers: Self.known, concealedBundleIDs: []) == nil)
        #expect(MenuBarItemManager.launchSettle(bundleID: nil, knownIdentifiers: Self.known, concealedBundleIDs: []) == nil)
    }

    @Test("A bundle ID that only starts like a tracked one isn't taken for it")
    func prefixIsNotAMatch() {
        #expect(MenuBarItemManager.launchSettle(bundleID: "com.example.track", knownIdentifiers: Self.known, concealedBundleIDs: []) == nil)
    }
}

/// #231: a launch of an app Standard's active assertion conceals starts no settle, since its item registers with no
/// extras menu bar and can't re-pair; every other launch settles as before.
@MainActor
@Suite("App launch settle under Standard's assertion")
struct ConcealedLaunchSettleTests {
    private static let known: Set<String> = ["com.example.hidden:Item-0", "com.example.shown:Clock"]

    nonisolated struct Row: Sendable, CustomTestStringConvertible {
        let hidden: Set<String>
        let allow: Set<String>
        let isActive: Bool
        let concealed: Set<String>
        var testDescription: String { "hidden \(hidden.sorted()), allow \(allow.sorted()), active \(isActive)" }
    }

    nonisolated static let rows: [Row] = [
        Row(hidden: ["com.example.hidden"], allow: ["com.example.shown"], isActive: true, concealed: ["com.example.hidden"]),
        Row(hidden: ["com.example.hidden"], allow: ["com.example.hidden", "com.example.shown"], isActive: true, concealed: []),
        Row(hidden: ["com.example.hidden"], allow: [], isActive: false, concealed: []),
        Row(hidden: [], allow: ["com.example.shown"], isActive: true, concealed: []),
    ]

    @Test("The concealed set is the hidden apps the installed assertion doesn't allow, and nothing without one", arguments: rows)
    func concealedSet(row: Row) {
        #expect(StandardAllowListHider.concealed(hidden: row.hidden, installedAllow: row.allow, isActive: row.isActive) == row.concealed)
    }

    @Test("A concealed tracked app starts no settle; an allowed tracked app still settles; untracked starts none")
    func concealedLaunchesDoNotSettle() {
        let concealed: Set<String> = ["com.example.hidden"]
        #expect(MenuBarItemManager.launchSettle(bundleID: "com.example.hidden", knownIdentifiers: Self.known, concealedBundleIDs: concealed) == nil)
        #expect(MenuBarItemManager.launchSettle(bundleID: "com.example.shown", knownIdentifiers: Self.known, concealedBundleIDs: concealed)
            == .appLaunched(bundleID: "com.example.shown"))
        #expect(MenuBarItemManager.launchSettle(bundleID: "com.example.unrelated", knownIdentifiers: Self.known, concealedBundleIDs: concealed) == nil)
        // With nothing concealed (no assertion), the hidden app's relaunch settles as it did before #231.
        #expect(MenuBarItemManager.launchSettle(bundleID: "com.example.hidden", knownIdentifiers: Self.known, concealedBundleIDs: [])
            == .appLaunched(bundleID: "com.example.hidden"))
    }

    /// A manager whose settles poll nothing (the real host would read the bar and prune the live position store), with
    /// its own store, whose launches see `concealed` as what Standard's assertion leaves out.
    private func manager(_ suites: ScratchSuites, concealed: Set<String>) -> MenuBarItemManager {
        let manager = MenuBarItemManager(defaultsStore: suites.store())
        manager.barSettling.attach(.idle)
        manager.knownItemIdentifiers = Self.known
        manager.concealedLaunchBundleIDs = { concealed }
        return manager
    }

    @Test("The item manager starts no settle for a concealed app's launch, and does for an allowed app's")
    func managerSkipsOnlyConcealedLaunches() {
        let suites = ScratchSuites(prefix: "ConcealedLaunchSettle")
        let concealed = manager(suites, concealed: ["com.example.hidden"])
        concealed.noteAppLaunched(bundleID: "com.example.hidden")
        #expect(!concealed.barSettling.isSettling)
        #expect(concealed.barSettling.expectedBundleIDs.isEmpty)

        let allowed = manager(suites, concealed: ["com.example.hidden"])
        allowed.noteAppLaunched(bundleID: "com.example.shown")
        #expect(allowed.barSettling.isSettling)
        #expect(allowed.barSettling.expectedBundleIDs == ["com.example.shown"])
    }

    @Test("Standard's hider reports what its assertion leaves out: nothing without one, after a stop or a failed activation, or while unsure of it")
    func hiderConcealedSet() async throws {
        let assessment = RecordingAssessment()
        let hider = StandardAllowListHider(assessment: assessment)
        hider.runningBundleIDs = { ["com.example.hidden", "com.example.shown"] }
        hider.allRunningBundleIDs = { ["com.example.hidden", "com.example.shown"] }
        defer { hider.stop() }
        #expect(hider.concealedBundleIDs.isEmpty, "no assertion yet")

        try await hider.apply(hidden: ["com.example.hidden"], hiddenSystemItems: [], alwaysAllowed: [])
        #expect(hider.concealedBundleIDs == ["com.example.hidden"], "a hidden app the assertion leaves out")

        // MenuBarAgent restarted: until the assertion is known to be back, nothing counts as concealed (#246 item 4).
        hider.noteAssertionUncertain()
        #expect(hider.concealedBundleIDs.isEmpty, "unsure whether the new agent holds the assertion")
        hider.noteAssertionReinstalled()
        #expect(hider.concealedBundleIDs == ["com.example.hidden"], "the assertion is back")

        try await hider.apply(hidden: ["com.example.hidden"], hiddenSystemItems: [], alwaysAllowed: ["com.example.hidden"])
        #expect(hider.concealedBundleIDs.isEmpty, "hidden but allowed, as a Present's app is")

        hider.stop()
        #expect(hider.concealedBundleIDs.isEmpty, "stopped")

        let failing = RecordingAssessment()
        failing.fails = true
        let refused = StandardAllowListHider(assessment: failing)
        refused.runningBundleIDs = { ["com.example.hidden"] }
        refused.allRunningBundleIDs = { ["com.example.hidden"] }
        defer { refused.stop() }
        await #expect(throws: (any Error).self) {
            try await refused.apply(hidden: ["com.example.hidden"], hiddenSystemItems: [], alwaysAllowed: [])
        }
        #expect(refused.concealedBundleIDs.isEmpty, "an activation that failed installed nothing")
    }

    /// #255, item 3: the assertion allows exactly what it was installed with, so a failed activation changes nothing it
    /// leaves out. B was allowed, by running or by being known, and stays allowed under the old assertion.
    @Test("A failed activation that would hide one more app leaves the set as the installed assertion has it", arguments: [true, false])
    func failedActivationKeepsTheInstalledSet(bRuns: Bool) async throws {
        let assessment = RecordingAssessment()
        let hider = StandardAllowListHider(assessment: assessment)
        let running: Set<String> = bRuns ? ["com.example.a", "com.example.b"] : ["com.example.a"]
        hider.runningBundleIDs = { running }
        hider.allRunningBundleIDs = { running }
        defer { hider.stop() }
        try await hider.apply(hidden: ["com.example.a"], hiddenSystemItems: [], alwaysAllowed: bRuns ? [] : ["com.example.b"])
        #expect(hider.concealedBundleIDs == ["com.example.a"])

        assessment.fails = true
        await #expect(throws: (any Error).self) {
            try await hider.apply(hidden: ["com.example.a", "com.example.b"], hiddenSystemItems: [], alwaysAllowed: [])
        }
        #expect(assessment.isActive, "the old assertion is still up")
        #expect(hider.concealedBundleIDs == ["com.example.a"], "B is still allowed by the assertion in force")
    }

    @Test("A restart's uncertainty ends with any activation that lands, and with a stop")
    func uncertaintyEnds() async throws {
        let assessment = RecordingAssessment()
        let hider = StandardAllowListHider(assessment: assessment)
        hider.runningBundleIDs = { ["com.example.hidden"] }
        hider.allRunningBundleIDs = { ["com.example.hidden"] }
        defer { hider.stop() }
        try await hider.apply(hidden: ["com.example.hidden"], hiddenSystemItems: [], alwaysAllowed: [])
        hider.noteAssertionUncertain()
        try await hider.reinstall()
        #expect(hider.concealedBundleIDs == ["com.example.hidden"], "the reinstall's activation landed")
        hider.noteAssertionUncertain()
        hider.stop()
        try await hider.apply(hidden: ["com.example.hidden"], hiddenSystemItems: [], alwaysAllowed: [])
        #expect(hider.concealedBundleIDs == ["com.example.hidden"], "a stop forgets it, and the next assertion is trusted")
    }
}

/// An assertion that lands at once, or fails when told to.
@MainActor
private final class RecordingAssessment: AssessmentControlling {
    struct Refused: Error {}
    private(set) var isActive = false
    var fails = false

    func activate(allowedBundleIDs _: [String], systemItems _: [AssessmentSystemItem], timeout _: TimeInterval) async throws {
        if fails { throw Refused() }
        isActive = true
    }

    func invalidate() {
        isActive = false
    }
}
