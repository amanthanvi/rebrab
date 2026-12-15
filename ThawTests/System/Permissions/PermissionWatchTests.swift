//
//  PermissionWatchTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCore
import Testing
@testable import Thaw

/// The permission watch (ONB-016): transitions only, never a startup value; Screen Recording taken back only on a
/// confirmed revocation or a refused capture; never a request. Fake reads, a private gate and private centers: no test
/// reads TCC or hears the app's own notifications.
@MainActor
@Suite("Permission watch", .serialized, .scratchDefaults)
struct PermissionWatchTests {
    // MARK: T1: transitions

    @Test("Accessibility lost and back reaches every owner once each; steady reads and subscribing send nothing")
    func transitions() async throws {
        let rig = Rig(trusted: true, screenRecording: true)
        let first = Collector(rig.watch.transitions())
        let second = Collector(rig.watch.transitions())
        for _ in 0 ..< 3 {
            rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "test")
        }
        rig.reads.trusted = false
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "test")
        #expect(!rig.permissions.accessibility.hasPermission)
        #expect(rig.watch.lostWhileRunning == [.accessibility])
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "test")
        rig.reads.trusted = true
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "test")
        let expected = [Transition(grant: .accessibility, granted: false), Transition(grant: .accessibility, granted: true)]
        try await first.wait(for: 2)
        try await second.wait(for: 2)
        try await Task.sleep(for: .milliseconds(50))
        #expect(first.values == expected)
        #expect(second.values == expected)
        #expect(rig.sleeps.trustChanges == 2, "each transition counts, lost and regained")
        #expect(rig.watch.lostWhileRunning.isEmpty)
        rig.asks.expectNone()
    }

    @Test("The tick reads Accessibility; a paused gate stops it; resuming reads both, Screen Recording though ungranted")
    func gate() async throws {
        let rig = Rig(trusted: true, screenRecording: false)
        let gate = IdleGate(center: NotificationCenter())
        rig.watch.start(rig.triggers(gate: gate))
        try await until { rig.reads.accessibilityReads >= 2 }
        #expect(rig.reads.preflightReads == 0, "the tick doesn't read an ungranted Screen Recording")
        gate.note(.displaysSlept)
        let paused = rig.reads.accessibilityReads
        try await Task.sleep(for: .milliseconds(250))
        #expect(rig.reads.accessibilityReads <= paused + 1, "at most a tick already queued")
        gate.note(.displaysWoke)
        try await until { rig.reads.preflightReads == 1 }
        rig.asks.expectNone()
    }

    @Test("The app's word that Accessibility is gone, macOS's list changing and an activation each read")
    func triggers() async throws {
        let rig = Rig(trusted: true, screenRecording: false)
        let triggers = rig.triggers(gate: IdleGate(center: NotificationCenter()), interval: 3600)
        rig.watch.start(triggers)
        rig.reads.trusted = false
        triggers.app.post(name: AccessibilityTrustSignal.lost, object: nil)
        try await until { !rig.permissions.accessibility.hasPermission }
        rig.reads.trusted = true
        triggers.system.post(name: AccessibilityTrustSignal.systemListChanged, object: nil)
        try await until { rig.permissions.accessibility.hasPermission }
        triggers.app.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        try await until { rig.reads.preflightReads == 1 }
        rig.asks.expectNone()
    }

    // MARK: T1-SR: Screen Recording

    @Test("A grant the probe set while the preflight reads false is never taken back, and nothing is deleted")
    func steadyFalseKeepsTheGrant() async throws {
        let rig = Rig(trusted: true, screenRecording: true, preflight: [false])
        let collector = Collector(rig.watch.transitions())
        let validity = rig.watchImageValidity()
        for _ in 0 ..< 4 {
            rig.watch.readNow(screenRecordingWhileUngranted: true, cause: "test")
        }
        await rig.watch.confirmationFinished()
        try await Task.sleep(for: .milliseconds(50))
        #expect(rig.permissions.screenRecording.hasPermission)
        #expect(collector.values.isEmpty)
        #expect(rig.capture.adopted.isEmpty && rig.capture.retired == 0)
        #expect(validity.removals == 0)
        validity.end()
    }

    @Test("A preflight that read true and reads false once is a blip; twice, a second apart, a revocation")
    func revocationNeedsTwoReads() async throws {
        let rig = Rig(trusted: true, screenRecording: true, preflight: [true, false, true, false, false])
        let collector = Collector(rig.watch.transitions())
        let validity = rig.watchImageValidity()
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "test")
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "test")
        await rig.watch.confirmationFinished()
        #expect(rig.permissions.screenRecording.hasPermission, "the second read said true")
        #expect(rig.sleeps.values == [PermissionWatch.confirmDelay])
        #expect(rig.capture.retired == 0)

        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "test")
        await rig.watch.confirmationFinished()
        #expect(!rig.permissions.screenRecording.hasPermission)
        #expect(rig.capture.adopted == [false])
        #expect(rig.capture.retired == 1, "every capture stream retired at once")
        #expect(rig.watch.lostWhileRunning == [.screenRecording])
        try await collector.wait(for: 1)
        #expect(collector.values == [Transition(grant: .screenRecording, granted: false)])
        try await until { validity.removals == 1 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(validity.removals == 1)
        validity.end()
        rig.asks.expectNone()
    }

    @Test("Back while running: adopted, owners told, and left pending a relaunch; the tick never read it meanwhile")
    func regain() async throws {
        let rig = Rig(trusted: true, screenRecording: true, preflight: [true, false, false])
        let collector = Collector(rig.watch.transitions())
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "test")
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "test")
        await rig.watch.confirmationFinished()
        let reads = rig.reads.preflightReads
        rig.reads.preflight = [true]
        rig.watch.readNow(screenRecordingWhileUngranted: false, cause: "tick")
        #expect(rig.reads.preflightReads == reads, "ungranted: the tick doesn't read it")
        rig.watch.readNow(screenRecordingWhileUngranted: true, cause: "activation")
        #expect(rig.permissions.screenRecording.hasPermission)
        #expect(rig.capture.adopted == [false, true])
        #expect(rig.watch.screenRecordingPendingRelaunch)
        #expect(rig.watch.lostWhileRunning.isEmpty)
        try await collector.wait(for: 2)
        #expect(collector.values.map(\.granted) == [false, true])
        rig.asks.expectNone()
    }

    @Test("A capture the person refused takes the grant back at once; with no grant it does nothing")
    func refusedCapture() async throws {
        let rig = Rig(trusted: true, screenRecording: true)
        rig.watch.captureDeclined()
        #expect(!rig.permissions.screenRecording.hasPermission)
        #expect(rig.capture.adopted == [false] && rig.capture.retired == 1)
        rig.watch.captureDeclined()
        #expect(rig.capture.retired == 1)
        rig.asks.expectNone()
    }

    // MARK: Fakes

    typealias Transition = PermissionWatch.Transition
}

/// Waits, a few seconds at most, for a condition the main actor's tasks make true.
@MainActor
private func until(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    for _ in 0 ..< 300 where !condition() {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(condition(), sourceLocation: sourceLocation)
}

@MainActor
private final class Reads {
    var trusted: Bool
    /// The preflight's answers in turn; the last one repeats.
    var preflight: [Bool]
    private(set) var accessibilityReads = 0
    private(set) var preflightReads = 0

    init(trusted: Bool, preflight: [Bool]) {
        self.trusted = trusted
        self.preflight = preflight
    }

    func accessibility() -> Bool {
        accessibilityReads += 1
        return trusted
    }

    func nextPreflight() -> Bool {
        preflightReads += 1
        return preflight.count > 1 ? preflight.removeFirst() : preflight[0]
    }
}

/// Every way a permission can ask: none may be used.
@MainActor
private final class Asks {
    var requests = 0
    var asyncChecks = 0
    var opens = 0

    func stub(granted: Bool) -> PermissionStub {
        PermissionStub(
            check: { granted },
            request: { [self] _ in requests += 1 },
            asyncCheck: { [self] in
                asyncChecks += 1
                return granted
            },
            openURL: { [self] _ in opens += 1 }
        )
    }

    func expectNone(sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(requests == 0 && asyncChecks == 0 && opens == 0, sourceLocation: sourceLocation)
    }
}

@MainActor
private final class CaptureLog {
    var adopted: [Bool] = []
    var seenTrue = 0
    var retired = 0
}

@MainActor
private final class Removals {
    var removals = 0
    var task: Task<Void, Never> = Task {}
    var suite = ""

    func end() {
        task.cancel()
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }
}

@MainActor
private final class SleepLog {
    var values: [Duration] = []
    /// AccessibilityTrustGeneration bumps, counted instead.
    var trustChanges = 0
}

@MainActor
private final class Collector {
    private(set) var values: [PermissionWatch.Transition] = []
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<PermissionWatch.Transition>) {
        task = Task { [weak self] in
            for await value in stream {
                self?.values.append(value)
            }
        }
    }

    isolated deinit {
        task?.cancel()
    }

    func wait(for count: Int) async throws {
        try await until { values.count >= count }
    }
}

@MainActor
private final class Rig {
    let reads: Reads
    let asks: Asks
    let capture: CaptureLog
    let sleeps: SleepLog
    let permissions: AppPermissions
    let watch: PermissionWatch

    init(trusted: Bool, screenRecording: Bool, preflight: [Bool]? = nil) {
        let reads = Reads(trusted: trusted, preflight: preflight ?? [screenRecording])
        let asks = Asks(), capture = CaptureLog(), sleeps = SleepLog()
        self.reads = reads
        self.asks = asks
        self.capture = capture
        self.sleeps = sleeps
        permissions = AppPermissions(
            accessibility: AccessibilityPermission(stub: asks.stub(granted: trusted)),
            screenRecording: ScreenRecordingPermission(stub: asks.stub(granted: screenRecording)),
            fullDiskAccess: FullDiskAccessPermission(stub: asks.stub(granted: true)),
            controlCenterAppList: ControlCenterAppListPermission(stub: asks.stub(granted: true))
        )
        permissions.stopAllChecks()
        watch = PermissionWatch(
            permissions: permissions,
            read: .init(accessibility: reads.accessibility, screenRecordingPreflight: reads.nextPreflight),
            capture: .init(
                adoptCache: { capture.adopted.append($0) },
                notePreflightSeenTrue: { capture.seenTrue += 1 },
                retireAll: { capture.retired += 1 }
            ),
            sleep: { sleeps.values.append($0) },
            trustChanged: { sleeps.trustChanges += 1 }
        )
    }

    func triggers(gate: IdleGate, interval: TimeInterval = 0.05) -> PermissionWatch.Triggers {
        PermissionWatch.Triggers(gate: gate, interval: interval, app: NotificationCenter(), system: NotificationCenter(), settle: .milliseconds(10))
    }

    /// ItemImageValidity following this rig's Screen Recording grant, counting deletions instead of deleting.
    func watchImageValidity() -> Removals {
        let removals = Removals()
        let screenRecording = permissions.screenRecording
        let suite = "PermissionWatchTests.\(UUID().uuidString)"
        let store = UserDefaults(suiteName: suite)!
        removals.suite = suite
        removals.task = ItemImageValidity.watch(
            initial: .init(screenRecording: screenRecording.hasPermission, usesAppIcons: false),
            changes: Observations { ItemImageValidity.Inputs(screenRecording: screenRecording.hasPermission, usesAppIcons: false) },
            store: store
        ) { removals.removals += 1 }
        return removals
    }
}
