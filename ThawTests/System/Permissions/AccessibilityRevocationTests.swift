//
//  AccessibilityRevocationTests.swift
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

/// Live Accessibility enforcement across Standard hiding, Per-app hiding, order writes,
/// restore, agent restart, and regain leftover replay (wringer 01#6, RC8, Opus R16).
@MainActor
@Suite("Accessibility revocation across mechanism boundaries", .serialized, .scratchDefaults)
struct AccessibilityRevocationTests {
    private static let tableContainer = PreferenceContainer.menuBar(home: "/nonexistent")
    private static let trackedContainer = PreferenceContainer.controlCenter(home: "/nonexistent")

    @Test("Standard hider drops assertion on pre-check revoke and suppresses stale post-await completion")
    func standardRevocationAndStaleCompletion() async throws {
        let assessment = HeldFakeAssessment()
        defer { assessment.release() }
        let trusted = AtomicTrustBox(true)
        let hider = StandardAllowListHider(assessment: assessment, isTrusted: { trusted.get() })
        hider.runningBundleIDs = { ["com.example.shown", "com.example.hidden"] }
        hider.allRunningBundleIDs = { ["com.example.shown", "com.example.hidden"] }
        defer { hider.stop() }

        // First install succeeds while trusted.
        assessment.holds = false
        try await hider.apply(hidden: ["com.example.hidden"], hiddenSystemItems: [], alwaysAllowed: [])
        #expect(assessment.isActive)
        #expect(hider.concealedBundleIDs == ["com.example.hidden"])

        // Revoking before reapply drops the assertion without calling activate again.
        trusted.set(false)
        try await hider.apply(hidden: ["com.example.hidden", "com.example.extra"], hiddenSystemItems: [], alwaysAllowed: [])
        #expect(!assessment.isActive, "pre-check revoke must drop any active assertion")
        #expect(assessment.activations == 1)
        #expect(hider.concealedBundleIDs.isEmpty)

        // Revoking mid-flight during await assessment.activate drops the newly installed assertion and suppresses stale publication.
        trusted.set(true)
        assessment.holds = true
        let inFlight = Task { @MainActor in
            try await hider.apply(hidden: ["com.example.hidden"], hiddenSystemItems: [], alwaysAllowed: [])
        }
        for _ in 0 ..< 10 where !assessment.isWaiting {
            await Task.yield()
        }
        #expect(assessment.isWaiting)
        trusted.set(false)
        assessment.release()
        try await inFlight.value

        #expect(!assessment.isActive, "post-await revoke must immediately invalidate the assertion")
        #expect(assessment.invalidations >= 2, "revocation must invalidate both pre-check and post-await assertions")
        #expect(hider.concealedBundleIDs.isEmpty, "stale completion must not publish concealed bundles")
    }

    @Test("Per-app mid-pass revocation stops before app 2 while preserving app 1's partial write and journal")
    func perAppMidPassRevocationPreservesPartialWrite() async throws {
        let directory = makeTempDirectory("perapp-mid-revoke")
        defer { try? FileManager.default.removeItem(at: directory) }
        let trusted = AtomicTrustBox(true)
        let list = TrackedApplications(pairs: [
            trackedPair("com.example.a", allowed: true),
            trackedPair("com.example.b", allowed: true),
        ])
        let basePreferences = InMemoryPreferences([
            Self.trackedContainer: [TrackedApplications.preferenceKey: try list.plist()],
        ])
        let preferences = AfterWritePreferences(base: basePreferences) {
            // Revoke trust immediately after app 1 lands.
            trusted.set(false)
        }
        let control = makeController(directory: directory, preferences: preferences)
        let modeSuite = ScratchDefaults.name("ax-revoke-perapp")
        defer { ScratchDefaults.remove(modeSuite) }
        let modeDefaults = try #require(UserDefaults(suiteName: modeSuite))
        modeDefaults.set(HidingBackendMode.perApp.rawValue, forKey: MenuBarMechanism.modeDefaultsKey)
        let mechanism = MenuBarMechanism(testing: control, modeDefaults: modeDefaults, isAccessibilityTrusted: { trusted.get() })

        await mechanism.applyPerApp(hide: ["com.example.a", "com.example.b"])

        #expect(basePreferences.writeCount == 1, "app 2 must not be written after trust drops mid-pass")
        #expect(try control.allowance.read().isAllowed(bundleID: "com.example.a") == false)
        #expect(try control.allowance.read().isAllowed(bundleID: "com.example.b") == true)
        #expect(mechanism.perAppHidden == ["com.example.a"], "partial write must be published, never discarded as stoodDown")
        #expect(mechanism.hasJournaledPerAppHides, "journal state must reflect app 1's landed write")
    }

    @Test("Order write refuses under MechanismLock when trust drops after lock read")
    func underLockOrderWriteRefusesOnRevoke() throws {
        let directory = makeTempDirectory("order-under-lock-revoke")
        defer { try? FileManager.default.removeItem(at: directory) }
        let trusted = AtomicTrustBox(true)
        let table: [String: PlistValue] = [
            "module:Clock": .real(0),
            "module:BentoBox-0": .real(151),
            "status:com.example.a::A": .real(200),
            "status:com.example.b::B": .real(260),
        ]
        let preferences = InMemoryPreferences([
            Self.tableContainer: [PositionTable.preferenceKey: .dictionary(table)],
        ])
        let control = makeController(directory: directory, preferences: preferences, reader: DrawnBarReader())
        let mechanism = MenuBarMechanism(testing: control, isAccessibilityTrusted: { trusted.get() })
        let store = MechanismPositionStore(mechanism: mechanism)

        // Flip trust to false on the first read inside PositionTableStore.write (after canWriteTable already passed).
        preferences.afterRead = { _, _ in
            trusted.set(false)
        }
        let hold = PositionWriteHold(label: "test") { true }
        let written = try ExplicitLayoutEdit.$isActive.withValue(true) {
            try store.patchPositions(["status:com.example.a::A": 300], hold: hold)
        }
        #expect(written.isEmpty, "under-lock trust drop must refuse the write")
        #expect(preferences.writeCount == 0, "no preference write may land after under-lock trust drop")
        #expect(try control.journal.load().table.isEmpty, "uncommitted journal entry must be rolled back")
    }

    @Test("Full restore refuses the order step while untrusted, keeps order journal, and still restores tracked hides")
    func fullRestoreKeepsTrackedRecoveryAndRefusesOrderWhenUntrusted() async throws {
        let directory = makeTempDirectory("restore-untrusted")
        defer { try? FileManager.default.removeItem(at: directory) }
        let trusted = AtomicTrustBox(true)
        let list = TrackedApplications(pairs: [trackedPair("com.example.a", allowed: true)])
        let table: [String: PlistValue] = [
            "module:Clock": .real(0),
            "module:BentoBox-0": .real(151),
            "status:com.example.a::A": .real(200),
            "status:com.example.b::B": .real(260),
            "status:com.example.c::C": .real(320),
        ]
        let preferences = InMemoryPreferences([
            Self.tableContainer: [PositionTable.preferenceKey: .dictionary(table)],
            Self.trackedContainer: [TrackedApplications.preferenceKey: try list.plist()],
        ])
        let control = makeController(directory: directory, preferences: preferences, reader: DrawnBarReader())
        _ = try control.allowance.setAllowed(false, bundleID: "com.example.a")
        _ = try control.table.write(plan: {
            try PositionPlanner.move(ItemKey("status:com.example.a::A"), .before, ItemKey("status:com.example.c::C"), in: $0)
        })
        let mechanism = MenuBarMechanism(testing: control, isAccessibilityTrusted: { trusted.get() })

        trusted.set(false)
        let report = await mechanism.restoreOriginalLayout()
        #expect(report.tracked?.replayed.map(\.key) == ["com.example.a"], "tracked recovery remains exempt from Accessibility")
        #expect(try control.allowance.read().isAllowed(bundleID: "com.example.a") == true)
        #expect(report.table == nil, "order restore must be refused while untrusted")
        #expect(!report.journalCleared)
        #expect(try !control.journal.load().table.isEmpty, "order journal must be preserved for later trusted restore")
    }

    @Test("Trusted regain replays leftover Per-app hides even in Standard mode")
    func trustedRegainReplaysLeftoverPerAppHidesInStandardMode() async throws {
        let directory = makeTempDirectory("regain-leftover")
        defer { try? FileManager.default.removeItem(at: directory) }
        let trusted = AtomicTrustBox(false)
        let list = TrackedApplications(pairs: [trackedPair("com.example.a", allowed: true)])
        let preferences = InMemoryPreferences([
            Self.trackedContainer: [TrackedApplications.preferenceKey: try list.plist()],
        ])
        let control = makeController(directory: directory, preferences: preferences)
        _ = try control.allowance.setAllowed(false, bundleID: "com.example.a")

        let modeSuite = ScratchDefaults.name("ax-revoke-regain")
        defer { ScratchDefaults.remove(modeSuite) }
        let modeDefaults = try #require(UserDefaults(suiteName: modeSuite))
        modeDefaults.set(HidingBackendMode.standard.rawValue, forKey: MenuBarMechanism.modeDefaultsKey)
        let mechanism = MenuBarMechanism(testing: control, modeDefaults: modeDefaults, isAccessibilityTrusted: { trusted.get() })

        // Launch-time replay skipped while untrusted sets pendingLeftoverPerAppReplay.
        let skippedReason = await mechanism.replayLeftoverPerAppHides(keeping: [])
        #expect(skippedReason == MenuBarMechanism.accessibilityMissingReason)
        #expect(mechanism.pendingLeftoverPerAppReplay)
        #expect(try control.allowance.read().isAllowed(bundleID: "com.example.a") == false)

        // Regaining trust runs the leftover replay through AppState.handleAccessibilityRegained even in Standard mode.
        trusted.set(true)
        let appState = AppState()
        let replayTask = appState.handleAccessibilityRegained(mechanism: mechanism, runRegainCheck: false)
        await replayTask?.value

        #expect(!mechanism.pendingLeftoverPerAppReplay)
        #expect(try control.allowance.read().isAllowed(bundleID: "com.example.a") == true)
        #expect(try control.journal.load().tracked.isEmpty)
    }

    @Test("unavailableReason and menuBarAgentRestarted stay live-trust gated (RC8)")
    func unavailableReasonAndAgentRestartEnforceLiveTrust() async throws {
        let directory = makeTempDirectory("restart-untrusted")
        defer { try? FileManager.default.removeItem(at: directory) }
        let trusted = AtomicTrustBox(true)
        let assessment = HeldFakeAssessment()
        defer { assessment.release() }
        assessment.holds = false
        let hider = StandardAllowListHider(assessment: assessment, isTrusted: { trusted.get() })
        hider.runningBundleIDs = { ["com.example.shown", "com.example.hidden"] }
        hider.allRunningBundleIDs = { ["com.example.shown", "com.example.hidden"] }
        defer { hider.stop() }
        try await hider.apply(hidden: ["com.example.hidden"], hiddenSystemItems: [], alwaysAllowed: [])
        #expect(assessment.activations == 1)

        let control = makeController(directory: directory, preferences: InMemoryPreferences([:]))
        let modeSuite = ScratchDefaults.name("ax-revoke-restart")
        defer { ScratchDefaults.remove(modeSuite) }
        let modeDefaults = try #require(UserDefaults(suiteName: modeSuite))
        modeDefaults.set(HidingBackendMode.standard.rawValue, forKey: MenuBarMechanism.modeDefaultsKey)
        let mechanism = MenuBarMechanism(
            testing: control,
            modeDefaults: modeDefaults,
            standard: hider,
            isAccessibilityTrusted: { trusted.get() },
            isHidingAllowed: true
        )
        #expect(mechanism.unavailableReason != MenuBarMechanism.accessibilityMissingReason)

        // Flip live trust immediately without waiting for PermissionWatch.
        hider.noteAssertionUncertain()
        trusted.set(false)
        #expect(mechanism.unavailableReason == MenuBarMechanism.accessibilityMissingReason)

        await mechanism.menuBarAgentRestarted(retryAfter: [])
        #expect(assessment.activations == 1, "agent restart must not reinstall while untrusted")
        #expect(hider.concealedBundleIDs.isEmpty, "agent restart while untrusted must not mark assertion reinstalled")

        // Trust dropping mid-restart stops Standard hiding instead of marking reinstalled.
        trusted.set(true)
        await mechanism.menuBarAgentRestarted(retryAfter: []) {
            trusted.set(false)
        }
        #expect(!assessment.isActive, "trust dropping during restart attempt must stop Standard hiding")
        #expect(hider.concealedBundleIDs.isEmpty)
    }

    // MARK: - Helpers

    private func makeTempDirectory(_ prefix: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "ax-revoke-\(prefix)-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func trackedPair(_ bundleID: String, allowed: Bool) -> TrackedApplications.Pair {
        .init(
            key: .dictionary(["bundle": .dictionary(["_0": .string(bundleID)])]),
            value: .dictionary(["isAllowed": .bool(allowed)])
        )
    }

    private func makeController(
        directory: URL,
        preferences: any PreferenceStore,
        reader: any BarReading = EmptyBarReader()
    ) -> MenuBarController {
        MenuBarController(
            stateDirectory: directory,
            preferences: preferences,
            home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")),
            reader: reader,
            requiresGrants: false,
            confirmTimeout: 0.1
        )
    }
}

private final class AtomicTrustBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(_ value: Bool) { self.value = value }
    func get() -> Bool { lock.withLock { value } }
    func set(_ newValue: Bool) { lock.withLock { value = newValue } }
}

private final class AfterWritePreferences: PreferenceStore, @unchecked Sendable {
    let base: InMemoryPreferences
    let onWrite: @Sendable () -> Void

    init(base: InMemoryPreferences, onWrite: @escaping @Sendable () -> Void) {
        self.base = base
        self.onWrite = onWrite
    }

    func read(_ key: String, in container: PreferenceContainer) throws -> PlistValue? {
        try base.read(key, in: container)
    }

    func write(_ value: PlistValue?, forKey key: String, in container: PreferenceContainer) throws {
        try base.write(value, forKey: key, in: container)
        onWrite()
    }
}

@MainActor
private final class HeldFakeAssessment: AssessmentControlling {
    private(set) var isActive = false
    private(set) var activations = 0
    private(set) var invalidations = 0
    var holds = true
    private var continuation: CheckedContinuation<Void, Never>?

    var isWaiting: Bool { continuation != nil }

    func activate(allowedBundleIDs _: [String], systemItems _: [AssessmentSystemItem], timeout _: TimeInterval) async throws {
        activations += 1
        if holds {
            await withCheckedContinuation { continuation = $0 }
        }
        isActive = true
    }

    func release() {
        let cont = continuation
        continuation = nil
        cont?.resume()
    }

    func invalidate() {
        invalidations += 1
        isActive = false
        release()
    }
}

private struct EmptyBarReader: BarReading {
    func snapshot() throws -> MenuBarSnapshot { MenuBarSnapshot(agentPID: 1, barFrame: nil, items: []) }
    func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot { try snapshot() }
}

private struct DrawnBarReader: BarReading {
    func snapshot() throws -> MenuBarSnapshot {
        MenuBarSnapshot(agentPID: 1, barFrame: CGRect(x: 0, y: 0, width: 1512, height: 24), items: [
            DrawnItem(kind: .systemItem, frame: CGRect(x: 1400, y: 0, width: 80, height: 24), ownerPID: 1, identifier: "Clock", label: "Clock", childIndex: 0),
            DrawnItem(kind: .statusItem, frame: CGRect(x: 1200, y: 0, width: 24, height: 24), ownerPID: 100, bundleID: "com.example.a", bundlePath: "/Applications/A.app", executableName: "A", label: "A", childIndex: 1),
            DrawnItem(kind: .statusItem, frame: CGRect(x: 1150, y: 0, width: 24, height: 24), ownerPID: 101, bundleID: "com.example.b", bundlePath: "/Applications/B.app", executableName: "B", label: "B", childIndex: 2),
        ])
    }

    func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot { try snapshot() }
}
