//
//  AccessibilityRegainAndWatchTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import MenuBarControl
import MenuBarControlCore
import MenuBarModel
import os
import Testing
@testable import Thaw

/// Per-app cleanup revocation, serialized leftover Per-app replay across regain, dynamic keep-lists,
/// and independent PermissionWatch transitions (wringer 01#6, Sol 2, Sol 3, Opus S1, Sol SF2).
@MainActor
@Suite("Accessibility regain replay, cleanup, and watch transitions", .serialized, .scratchDefaults)
struct AccessibilityRegainAndWatchTests {
    static let trackedContainer = PreferenceContainer.controlCenter(home: "/nonexistent")

    @Test("Per-app cleanup leaves pre-existing tracked journal intact when trust lapses during preference read (Sol 3)")
    func perAppCleanupLeavesJournalIntactOnReadHookRevocation() throws {
        let directory = makeTempDirectory("perapp-cleanup-revoke")
        defer { try? FileManager.default.removeItem(at: directory) }
        let trusted = RegainTrustBox(true)
        let list = TrackedApplications(pairs: [trackedPair("com.example.a", allowed: true)])
        let basePreferences = InMemoryPreferences([
            Self.trackedContainer: [TrackedApplications.preferenceKey: try list.plist()],
        ])
        let setupControl = makeController(directory: directory, preferences: basePreferences)
        _ = try setupControl.allowance.setAllowed(false, bundleID: "com.example.a")
        basePreferences.externalWrite(
            try TrackedApplications(pairs: [trackedPair("com.example.a", allowed: true)]).plist(),
            forKey: TrackedApplications.preferenceKey,
            in: Self.trackedContainer
        )
        let priorJournal = try setupControl.journal.load()
        #expect(priorJournal.tracked["com.example.a"] != nil)

        // Revoke trust inside the preference read hook right before switchedBackOn cleanup runs.
        let readRevokePrefs = OnReadPreferences(base: basePreferences) { trusted.set(false) }
        let control = makeController(directory: directory, preferences: readRevokePrefs)
        let auth = LiveAccessibilityTrust.makeUnderLockGuard(isTrusted: { trusted.get() })
        let outcome = MenuBarMechanism.perAppPass(
            hide: [],
            leftAlone: [],
            control: control,
            isTrusted: { trusted.get() },
            authorizeBeforeWrite: auth
        )
        #expect(outcome.stoodDown && !outcome.wroteAny && outcome.leftAlone.isEmpty)
        #expect(try control.journal.load() == priorJournal, "tracked recovery journal must stay intact when trust drops during read")

        // Also verify trust-generation change while currently trusted refuses cleanup under lock.
        trusted.set(true)
        let generation = OSAllocatedUnfairLock(initialState: UInt64(0))
        let genAuth = AccessibilityTrustGeneration.$forTesting.withValue(generation) {
            LiveAccessibilityTrust.makeUnderLockGuard(isTrusted: { trusted.get() })
        }
        let genBumpPrefs = OnReadPreferences(base: basePreferences) { generation.withLock { $0 &+= 1 } }
        let genControl = makeController(directory: directory, preferences: genBumpPrefs)
        let genOutcome = MenuBarMechanism.perAppPass(
            hide: [],
            leftAlone: [],
            control: genControl,
            isTrusted: { trusted.get() },
            authorizeBeforeWrite: genAuth
        )
        #expect(genOutcome.stoodDown && !genOutcome.wroteAny)
        #expect(try genControl.journal.load() == priorJournal, "trust-generation bump during read must preserve journal")
    }

    @Test("Regain while leftover Per-app replay worker is blocked serializes and replays under the new generation (Sol 2)")
    func regainBeforeBlockedReplayWorkerReturnsCompletesReplay() async throws {
        let directory = makeTempDirectory("regain-blocked-replay")
        defer { try? FileManager.default.removeItem(at: directory) }
        let trusted = RegainTrustBox(true)
        let list = TrackedApplications(pairs: [trackedPair("com.example.a", allowed: true)])
        let basePreferences = InMemoryPreferences([
            Self.trackedContainer: [TrackedApplications.preferenceKey: try list.plist()],
        ])
        let setupControl = makeController(directory: directory, preferences: basePreferences)
        _ = try setupControl.allowance.setAllowed(false, bundleID: "com.example.a")

        let readGate = FirstReadBlockingPreferences(base: basePreferences)
        defer { readGate.release() }
        let control = makeController(directory: directory, preferences: readGate)
        let modeSuite = ScratchDefaults.name("ax-revoke-sol2")
        defer { ScratchDefaults.remove(modeSuite) }
        let modeDefaults = try #require(UserDefaults(suiteName: modeSuite))
        modeDefaults.set(HidingBackendMode.standard.rawValue, forKey: MenuBarMechanism.modeDefaultsKey)
        let mechanism = MenuBarMechanism(testing: control, modeDefaults: modeDefaults, isAccessibilityTrusted: { trusted.get() })

        // Start initial replay in Standard mode; worker blocks inside the first preference read.
        let generation = OSAllocatedUnfairLock(initialState: UInt64(0))
        let initialTask = AccessibilityTrustGeneration.$forTesting.withValue(generation) {
            mechanism.reserveLeftoverReplay(keeping: { [] })
        }
        for _ in 0 ..< 100 where !readGate.isBlocked {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(readGate.isBlocked && mechanism.pendingLeftoverPerAppReplay)

        // Trust cycles (revoke -> regain) BEFORE the blocked worker returns.
        trusted.set(false)
        generation.withLock { $0 &+= 1 }
        trusted.set(true)
        generation.withLock { $0 &+= 1 }
        let appState = AppState()
        let regainTask = AccessibilityTrustGeneration.$forTesting.withValue(generation) {
            appState.handleAccessibilityRegained(mechanism: mechanism, runRegainCheck: false)
        }

        // Release blocked gen-1 worker: it refuses under lock, then serialized retry runs under the new generation.
        readGate.release()
        _ = await initialTask?.value
        await regainTask?.value

        #expect(!mechanism.pendingLeftoverPerAppReplay)
        #expect(try setupControl.allowance.read().isAllowed(bundleID: "com.example.a") == true, "serialized retry must unhide leftover app")
        #expect(try setupControl.journal.load().tracked.isEmpty)
    }

    @Test("Regain in Per-app mode computes keep-list dynamically so current hidden apps are not unhidden (Opus S1)")
    func regainComputesKeepListDynamicallyInPerAppMode() async throws {
        let directory = makeTempDirectory("regain-dynamic-keep")
        defer { try? FileManager.default.removeItem(at: directory) }
        let trusted = RegainTrustBox(false)
        let list = TrackedApplications(pairs: [
            trackedPair("com.example.keep", allowed: true),
            trackedPair("com.example.unhide", allowed: true),
        ])
        let preferences = InMemoryPreferences([
            Self.trackedContainer: [TrackedApplications.preferenceKey: try list.plist()],
        ])
        let control = makeController(directory: directory, preferences: preferences)
        _ = try control.allowance.setAllowed(false, bundleID: "com.example.keep")
        _ = try control.allowance.setAllowed(false, bundleID: "com.example.unhide")

        let modeSuite = ScratchDefaults.name("ax-revoke-s1")
        defer { ScratchDefaults.remove(modeSuite) }
        let modeDefaults = try #require(UserDefaults(suiteName: modeSuite))
        modeDefaults.set(HidingBackendMode.standard.rawValue, forKey: MenuBarMechanism.modeDefaultsKey)
        let mechanism = MenuBarMechanism(testing: control, modeDefaults: modeDefaults, isAccessibilityTrusted: { trusted.get() })

        // Launch-time replay in Standard mode is refused while untrusted (keep-list would have been empty then).
        let skipped = await mechanism.replayLeftoverPerAppHides(keeping: [])
        #expect(skipped == MenuBarMechanism.accessibilityMissingReason && mechanism.pendingLeftoverPerAppReplay)

        // Before regain, user switches to Per-app mode with com.example.keep assigned to Hidden.
        modeDefaults.set(HidingBackendMode.perApp.rawValue, forKey: MenuBarMechanism.modeDefaultsKey)
        let appState = AppState()
        let controllerSuite = ScratchDefaults.name("ax-revoke-ctrl")
        defer { ScratchDefaults.remove(controllerSuite) }
        let controller = RebrabSectionController(
            context: nil,
            hider: mechanism,
            defaults: try #require(UserDefaults(suiteName: controllerSuite)),
            ownBundleIDs: []
        )
        let keepItem = MenuBarItem(
            tag: MenuBarItemTag(namespace: .string("com.example.keep"), title: "Keep", instanceIndex: 0),
            windowID: 5001,
            ownerPID: 200,
            sourcePID: 200,
            bounds: CGRect(x: 1000, y: 0, width: 24, height: 24),
            title: "Keep",
            isOnScreen: true
        )
        controller.commit(reapply: false) { $0.setSection(.hidden, identifiers: [keepItem.uniqueIdentifier], drawn: []) }
        #expect(controller.currentPlan().hiddenApps == ["com.example.keep"])
        appState.menuBarManager.sectionController = controller

        // Regain computes keep-list dynamically (["com.example.keep"]) BEFORE refreshHidingAvailability runs.
        trusted.set(true)
        let replayTask = appState.handleAccessibilityRegained(mechanism: mechanism, runRegainCheck: false)
        await replayTask?.value

        #expect(!mechanism.pendingLeftoverPerAppReplay)
        #expect(try control.allowance.read().isAllowed(bundleID: "com.example.unhide") == true, "leftover app not in current plan must be unhidden")
        #expect(try control.allowance.read().isAllowed(bundleID: "com.example.keep") == false, "app hidden by current Per-app plan must stay hidden")
    }

    @Test("Direct refreshPermissionsState cannot swallow Accessibility loss from PermissionWatch (Sol SF2)")
    func directRefreshCannotSwallowPermissionWatchTransition() async {
        let trusted = RegainTrustBox(true)
        let axStub = PermissionStub(
            check: { trusted.get() },
            request: { $0(false, true) },
            asyncCheck: { trusted.get() },
            openURL: { _ in }
        )
        let deniedStub = PermissionStub(
            check: { false },
            request: { $0(false, true) },
            asyncCheck: { false },
            openURL: { _ in }
        )
        let permissions = AppPermissions(
            accessibility: AccessibilityPermission(stub: axStub),
            screenRecording: ScreenRecordingPermission(stub: deniedStub),
            fullDiskAccess: FullDiskAccessPermission(stub: deniedStub),
            controlCenterAppList: ControlCenterAppListPermission(stub: deniedStub)
        )
        var trustBumps = 0
        let watch = PermissionWatch(
            permissions: permissions,
            read: .init(accessibility: { trusted.get() }, screenRecordingPreflight: { false }),
            capture: .init(adoptCache: { _ in }, notePreflightSeenTrue: {}, retireAll: {}),
            trustChanged: { trustBumps += 1 }
        )
        let stream = watch.transitions()
        var received: [PermissionWatch.Transition] = []
        let reader = Task { @MainActor in
            for await transition in stream {
                received.append(transition)
                break
            }
        }

        // Revoke trust and run a direct refreshPermissionsState() BEFORE PermissionWatch reads.
        trusted.set(false)
        await permissions.refreshPermissionsState()
        #expect(!permissions.accessibility.hasPermission)

        watch.readNow(screenRecordingWhileUngranted: false, cause: "test direct refresh race")
        for _ in 0 ..< 20 where received.isEmpty { await Task.yield() }
        reader.cancel()

        #expect(trustBumps == 1, "PermissionWatch must still bump trust generation after direct refresh")
        #expect(watch.lostWhileRunning.contains(.accessibility))
        #expect(received == [.init(grant: .accessibility, granted: false)])
    }

    // MARK: - Helpers

    func makeTempDirectory(_ prefix: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "ax-regain-\(prefix)-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func trackedPair(_ bundleID: String, allowed: Bool) -> TrackedApplications.Pair {
        .init(
            key: .dictionary(["bundle": .dictionary(["_0": .string(bundleID)])]),
            value: .dictionary(["isAllowed": .bool(allowed)])
        )
    }

    func makeController(directory: URL, preferences: any PreferenceStore, requiresGrants: Bool = false) -> MenuBarController {
        MenuBarController(
            stateDirectory: directory,
            preferences: preferences,
            home: "/nonexistent",
            lock: MechanismLock.at(directory.appending(path: "mechanism.lock")),
            reader: RegainEmptyBarReader(),
            requiresGrants: requiresGrants,
            confirmTimeout: 0.1
        )
    }
}

final class RegainTrustBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    private var refuseOnce = false
    init(_ value: Bool) { self.value = value }
    func get() -> Bool {
        lock.withLock {
            if refuseOnce {
                refuseOnce = false
                return false
            }
            return value
        }
    }
    func set(_ newValue: Bool) { lock.withLock { value = newValue } }
    func refuseNextRead() { lock.withLock { refuseOnce = true } }
}

private struct RegainEmptyBarReader: BarReading {
    func snapshot() throws -> MenuBarSnapshot { MenuBarSnapshot(agentPID: 1, barFrame: nil, items: []) }
    func settledSnapshot(timeout _: TimeInterval, interval _: TimeInterval) throws -> MenuBarSnapshot { try snapshot() }
}

final class OnReadPreferences: PreferenceStore, @unchecked Sendable {
    let base: InMemoryPreferences
    let onRead: @Sendable () -> Void

    init(base: InMemoryPreferences, onRead: @escaping @Sendable () -> Void) {
        self.base = base
        self.onRead = onRead
    }

    func read(_ key: String, in container: PreferenceContainer) throws -> PlistValue? {
        let value = try base.read(key, in: container)
        onRead()
        return value
    }

    func write(_ value: PlistValue?, forKey key: String, in container: PreferenceContainer) throws {
        try base.write(value, forKey: key, in: container)
    }
}

final class FirstReadBlockingPreferences: PreferenceStore, @unchecked Sendable {
    let base: InMemoryPreferences
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var blockedOnce = false
    private var currentlyBlocked = false
    private var writes = 0

    init(base: InMemoryPreferences) { self.base = base }
    var isBlocked: Bool { lock.withLock { currentlyBlocked } }
    var writeCount: Int { lock.withLock { writes } }

    func release() {
        let shouldSignal: Bool = lock.withLock {
            let wasBlocked = currentlyBlocked
            currentlyBlocked = false
            blockedOnce = true
            return wasBlocked
        }
        if shouldSignal { semaphore.signal() }
    }

    func read(_ key: String, in container: PreferenceContainer) throws -> PlistValue? {
        let shouldWait: Bool = lock.withLock {
            guard !blockedOnce else { return false }
            blockedOnce = true
            currentlyBlocked = true
            return true
        }
        if shouldWait {
            _ = semaphore.wait(timeout: .now() + 5)
        }
        return try base.read(key, in: container)
    }

    func write(_ value: PlistValue?, forKey key: String, in container: PreferenceContainer) throws {
        lock.withLock { writes += 1 }
        try base.write(value, forKey: key, in: container)
    }
}
