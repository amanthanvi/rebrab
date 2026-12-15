//
//  SettingsProcessHostTests.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import AppKit
import Observation
import Testing
@testable import Thaw

/// Waits on the main actor until the condition holds, or gives up after the timeout.
///
/// It returns as soon as the condition holds, so the limit costs nothing when the link works and only
/// bounds a link that never delivers. It is long because every test here shares one main actor with the
/// rest of the suite: on a CI runner that actor has been held for 30 to 45 seconds at a stretch,
/// and a test whose message is queued behind that waits just as long. A shorter limit then fails a
/// working link, which is how these tests flaked at 15 seconds.
@MainActor
func settingsLinkWait(timeout: Duration = .seconds(90), until condition: () -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while !condition() {
        guard clock.now < deadline else {
            // A main actor stalled past the deadline wakes this ahead of the delivery queued behind it.
            for _ in 0 ..< 3 {
                await mainActorQueueDrained()
            }
            return condition()
        }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return true
}

/// Waits briefly for the dispatch read source's cancellation handler to close the read descriptor,
/// returning `(true, -1, EPIPE)` once a 1-byte write fails with `EPIPE`.
@MainActor
func waitForBrokenPipe(
    on writeHandle: FileHandle,
    timeout: Duration = .seconds(5)
) async -> (broken: Bool, wrote: Int, writeError: Int32) {
    let writeFD = writeHandle.fileDescriptor
    _ = fcntl(writeFD, F_SETNOSIGPIPE, 1)
    let probe: [UInt8] = [0x0A]
    let deadline = ContinuousClock.now + timeout
    var lastWrote = 0
    var lastError: Int32 = 0
    while true {
        let wrote = probe.withUnsafeBytes { Darwin.write(writeFD, $0.baseAddress, 1) }
        let writeError = errno
        lastWrote = wrote
        lastError = writeError
        if wrote == -1 && writeError == EPIPE {
            return (true, wrote, writeError)
        }
        if ContinuousClock.now >= deadline {
            return (false, lastWrote, lastError)
        }
        try? await Task.sleep(for: .milliseconds(2))
    }
}

/// A cancellation-aware test sleeper that never wakes on wall time; only `wake()` or task cancellation releases it.
@MainActor
final class ControlledDrainSleeper {
    var targets = [ContinuousClock.Instant]()
    private var wakeContinuation: AsyncStream<Void>.Continuation?

    func sleep(until target: ContinuousClock.Instant) async throws {
        targets.append(target)
        try Task.checkCancellation()
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        wakeContinuation = continuation
        for await _ in stream {
            return
        }
        try Task.checkCancellation()
    }

    func wake() {
        wakeContinuation?.yield()
        wakeContinuation?.finish()
        wakeContinuation = nil
    }
}

/// A deterministic async barrier used by tests to pause and release a task at a known entry point.
@MainActor
final class SettingsDrainTestGate {
    private(set) var hasEntered = false
    private var isReleased = false
    private var waiter: CheckedContinuation<Void, Never>?

    func enterAndWait() async {
        hasEntered = true
        guard !isReleased else { return }
        await withCheckedContinuation { waiter = $0 }
    }

    func release() {
        isReleased = true
        waiter?.resume()
        waiter = nil
    }
}

/// The settings process as the host sees it, played by pipes in this process.
@MainActor
final class FakeSettingsChild {
    struct Launched {
        let arguments: [String]
        let onEnd: @Sendable (Int32) -> Void
        let toChild: Pipe
        let fromChild: Pipe
        let end: SettingsLinkEndpoint
    }

    var isRunning = true
    var failsToLaunch = false
    private(set) var launches = [Launched]()
    private(set) var received = [SettingsLinkMessage]()

    /// What reached the child, leaving out the notices any defaults write in the test process sends.
    var receivedMessages: [SettingsLinkMessage] {
        received.filter { $0 != .settingsChanged }
    }

    func launch(arguments: [String], onEnd: @escaping @Sendable (Int32) -> Void) throws -> SettingsProcessHost.Child {
        if failsToLaunch {
            throw CocoaError(.fileNoSuchFile)
        }
        let toChild = Pipe()
        let fromChild = Pipe()
        let end = SettingsLinkEndpoint(
            input: toChild.fileHandleForReading,
            output: fromChild.fileHandleForWriting,
            onMessage: { [weak self] in self?.received.append($0) }
        )
        launches.append(Launched(arguments: arguments, onEnd: onEnd, toChild: toChild, fromChild: fromChild, end: end))
        return SettingsProcessHost.Child(
            processIdentifier: -1,
            isRunning: { [weak self] in self?.isRunning ?? false },
            fromChild: fromChild.fileHandleForReading,
            toChild: toChild.fileHandleForWriting
        )
    }
}

/// A page's live state, which the host watches and sends.
@MainActor
@Observable
private final class StatusSource {
    var value = 0
}

/// What the host asked the app to do.
@MainActor
private final class AppSideCalls {
    var reloads = 0
    var openedInApp = [String]()
    var pagesChanged = [String]()
    var quits = 0
    var processEnds = 0
    var storeReloads = 0
    var requests = [String]()
    var commands = [String]()
    /// Each read and the page's end, in the order the host ran them.
    var steps = [String]()
    /// Optional hook run synchronously on `.pageChanged` (to test same-turn retirement races).
    var onPageChanged: (() -> Void)?
    /// Optional hook run synchronously on `reloadSettings` (to advance a controlled clock during backlog tests).
    var onReloadSettings: (() -> Void)?
    /// Optional hook run synchronously on `.quit` (to advance a controlled clock after an observed terminal Quit).
    var onQuit: (() -> Void)?
    /// Optional async gate for `"test.gated"` requests.
    var onGatedRequestEntered: (() -> Void)?
    var gatedRequestContinuation: CheckedContinuation<Void, Never>?
    /// A topic the host keeps sending, so a test can count the watches left running.
    let status = StatusSource()

    func side() -> SettingsProcessHost.AppSide {
        SettingsProcessHost.AppSide(
            reloadSettings: {
                self.reloads += 1
                self.steps.append("settings")
                self.onReloadSettings?()
            },
            openInApp: { self.openedInApp.append($0) },
            pageChanged: {
                self.pagesChanged.append($0)
                self.onPageChanged?()
            },
            quit: {
                self.quits += 1
                self.onQuit?()
            },
            features: [SettingsAppFeature(
                statuses: ["test.status": { SettingsLinkPayload.encode(self.status.value) }],
                commands: ["test.command": { _ in self.commands.append("test.command") }],
                requests: [
                    "test.request": { _ in
                        self.requests.append("test.request")
                        return Data("ok".utf8)
                    },
                    "test.gated": { _ in
                        self.requests.append("test.gated")
                        self.onGatedRequestEntered?()
                        await withCheckedContinuation { continuation in
                            self.gatedRequestContinuation = continuation
                        }
                        return Data("done".utf8)
                    },
                ],
                reload: { self.steps.append("page") },
                stores: ["test.store": {
                    self.storeReloads += 1
                    self.steps.append("store")
                }],
                processEnded: {
                    self.processEnds += 1
                    self.steps.append("ended")
                }
            )]
        )
    }
}

@Suite("Settings process host", .serialized, .scratchDefaults)
@MainActor
struct SettingsProcessHostTests {
    private let child = FakeSettingsChild()
    private let calls = AppSideCalls()

    private func host(
        isEnabled: Bool = true,
        childArguments: [String] = [],
        drainTimeout: Duration = .milliseconds(500),
        maximumQueuedInputBytes: Int = SettingsLinkEndpoint.maximumQueuedInputBytes,
        now: @escaping @MainActor () -> ContinuousClock.Instant = { .now },
        sleepUntil: @escaping SettingsLinkEndpoint.SleepUntil = { try await Task.sleep(until: $0, clock: .continuous) }
    ) -> SettingsProcessHost {
        let child = child
        return SettingsProcessHost(
            app: calls.side(),
            isEnabled: { isEnabled },
            launch: { try child.launch(arguments: $0, onEnd: $1) },
            childArguments: childArguments,
            drainTimeout: drainTimeout,
            maximumQueuedInputBytes: maximumQueuedInputBytes,
            now: now,
            sleepUntil: sleepUntil
        )
    }

    @Test("Settings runs in its own process unless the setting is turned off")
    func onByDefault() {
        #expect(Defaults.DefaultValue.settingsInOwnProcess)
    }

    @Test("Nothing starts while the setting is off, in Simple Mode, or for a pane that needs the app")
    func declinedOpens() {
        #expect(!host(isEnabled: false).show(pane: "General", simpleMode: false))
        let host = host()
        #expect(!host.show(pane: "General", simpleMode: true))
        #expect(!host.show(pane: "Menu Bar Layout", simpleMode: false))
        #expect(child.launches.isEmpty)
    }

    @Test("The first open starts the process on the pane and sends its initial feature status")
    func launchSendsInitialStatus() async throws {
        let host = host()
        #expect(host.show(pane: "About", simpleMode: false))
        #expect(child.launches.map(\.arguments) == [["--settings", "About", "--link-version", String(SettingsLinkVersion.current)]])
        let launchStatus = SettingsLinkMessage.status(topic: "test.status", payload: try #require(SettingsLinkPayload.encode(calls.status.value)))
        #expect(await settingsLinkWait { child.receivedMessages.contains(launchStatus) })
    }

    @Test("The process starts with the app's testing arguments after its pane, so its captures are refused as the app's are")
    func launchCarriesTestingArguments() {
        let testing = [TestingLaunchOptions.noItemCaptureArgument, "YES", TestingWriteScope.argument, "a.b"]
        let host = host(childArguments: testing)
        #expect(host.show(pane: "About", simpleMode: false))
        #expect(child.launches.map(\.arguments) == [["--settings", "About", "--link-version", String(SettingsLinkVersion.current)] + testing])
        #expect(SettingsProcessRoute.launchPane(in: child.launches[0].arguments) == "About", "the pane still follows --settings")
    }

    @Test("An open while the process runs brings it to the pane instead of starting another")
    func runningProcessIsReused() async {
        let host = host()
        #expect(host.show(pane: "General", simpleMode: false))
        #expect(host.show(pane: "Privacy", simpleMode: false))
        #expect(child.launches.count == 1)
        #expect(await settingsLinkWait { child.receivedMessages.contains(.show(pane: "Privacy")) })
    }

    @Test("Each message from the process reaches the app")
    func messagesReachTheApp() async throws {
        let host = host()
        #expect(host.show(pane: "General", simpleMode: false))
        let end = try #require(child.launches.first?.end)
        for message: SettingsLinkMessage in [
            .openInApp(pane: "Menu Bar Layout"), .pageChanged(pane: "About"), .quit,
            .show(pane: "General"), .settingsChanged,
        ] {
            end.send(message)
        }
        #expect(
            await settingsLinkWait { calls.quits == 1 && calls.reloads > 0 },
            "Gave up waiting for the app to receive quit and the settings notice; quits \(calls.quits), reloads \(calls.reloads), opened \(calls.openedInApp), pages \(calls.pagesChanged)"
        )
        #expect(calls.openedInApp == ["Menu Bar Layout"])
        #expect(calls.pagesChanged == ["About"])
    }

    @Test("A process that ended is started again on the next open")
    func endedProcessIsRestarted() async throws {
        let host = host()
        #expect(host.show(pane: "General", simpleMode: false))
        let first = try #require(child.launches.first)
        try first.fromChild.fileHandleForWriting.close()
        first.onEnd(0)
        #expect(await settingsLinkWait { calls.processEnds == 1 })
        #expect(host.show(pane: "About", simpleMode: false))
        #expect(child.launches.count == 2)
    }

    @Test("The end of an earlier process leaves the one started after it alone")
    func staleEndIsIgnored() async throws {
        let host = host()
        #expect(host.show(pane: "General", simpleMode: false))
        let first = try #require(child.launches.first)
        child.isRunning = false
        try first.fromChild.fileHandleForWriting.close()
        #expect(host.show(pane: "About", simpleMode: false))
        #expect(await settingsLinkWait { child.launches.count == 2 })
        child.isRunning = true
        first.onEnd(0)
        await mainActorQueueDrained()
        #expect(host.show(pane: "Privacy", simpleMode: false))
        #expect(child.launches.count == 2)
    }

    @Test("A process that stopped before its end was handled is let go once when the next one starts")
    func stoppedProcessIsRetiredOnce() async throws {
        let host = host()
        #expect(host.show(pane: "General", simpleMode: false))
        let first = try #require(child.launches.first)
        child.isRunning = false
        try first.fromChild.fileHandleForWriting.close()
        #expect(host.show(pane: "About", simpleMode: false))
        #expect(await settingsLinkWait { child.launches.count == 2 })
        #expect(calls.processEnds == 1, "the pages let go of the first process")
        child.isRunning = true
        first.onEnd(0)
        await mainActorQueueDrained()
        #expect(calls.processEnds == 1, "its late end changes nothing")

        let changed = try SettingsLinkMessage.status(topic: "test.status", payload: #require(SettingsLinkPayload.encode(7)))
        calls.status.value = 7
        #expect(await settingsLinkWait { child.receivedMessages.contains(changed) })
        await mainActorQueueDrained()
        #expect(child.receivedMessages.count { $0 == changed } == 1, "only the new process's watch sends the change")
    }

    @Test("A process that ends reads the settings and stores again, since its last notice may not have arrived")
    func endReadsEverythingAgain() async throws {
        let host = host()
        #expect(host.show(pane: "General", simpleMode: false))
        let launched = try #require(child.launches.first)
        // The process closed its end before its notice went out, so the notice never reaches the app.
        try launched.fromChild.fileHandleForWriting.close()
        #expect(await settingsLinkWait { !host.isLinked })
        calls.steps = []
        launched.onEnd(0)
        #expect(await settingsLinkWait { calls.processEnds == 1 })
        #expect(calls.steps == ["settings", "page", "store", "ended"])
        await mainActorQueueDrained()
        #expect(calls.steps.count == 4, "the reads send nothing that comes back")
    }

    @Test("The late end of an earlier process reads nothing again")
    func staleEndReadsNothing() async throws {
        let host = host()
        #expect(host.show(pane: "General", simpleMode: false))
        let first = try #require(child.launches.first)
        child.isRunning = false
        try first.fromChild.fileHandleForWriting.close()
        #expect(host.show(pane: "About", simpleMode: false))
        #expect(await settingsLinkWait { child.launches.count == 2 })
        #expect(calls.storeReloads == 1, "letting go of the stopped process read the stores")
        child.isRunning = true
        first.onEnd(0)
        await mainActorQueueDrained()
        #expect(calls.storeReloads == 1)
        #expect(calls.processEnds == 1)
    }

    @Test("A process that fails to start leaves the app to show Settings, and the next open tries again")
    func failedLaunch() {
        let host = host()
        child.failsToLaunch = true
        #expect(!host.show(pane: "General", simpleMode: false))
        child.failsToLaunch = false
        #expect(host.show(pane: "General", simpleMode: false))
        #expect(child.launches.count == 1)
    }

    @Test("The app's window tells the process it's up only once it becomes key")
    func appWindowWaitsForKey() async throws {
        let host = host()
        let window = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
        host.appWindowOpened(window)
        #expect(host.show(pane: "General", simpleMode: false))
        host.appWindowOpened(window)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!child.receivedMessages.contains(.shownInApp), "Nothing is sent before the window is key")
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        #expect(await settingsLinkWait { child.receivedMessages.contains(.shownInApp) })
        #expect(child.receivedMessages.count { $0 == .shownInApp } == 1)
    }

    @Test("The app's window opens where the process's window was, for that hand-over only")
    func appWindowTakesTheHandedOverFrame() async throws {
        let host = host()
        #expect(host.show(pane: "General", simpleMode: false))
        let end = try #require(child.launches.first?.end)
        let frame = CGRect(x: 120, y: 80, width: 1018, height: 720)
        end.send(.openInApp(pane: "Menu Bar Layout", frame: frame))
        #expect(await settingsLinkWait { calls.openedInApp == ["Menu Bar Layout"] })
        let window = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
        host.appWindowOpened(window)
        #expect(window.frame == frame)
        let later = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
        host.appWindowOpened(later)
        #expect(later.frame == .zero, "A window opened later keeps its own place")
    }

    @Test("A later app window replaces the wait for an earlier one")
    func laterAppWindowReplacesWait() async throws {
        let host = host()
        let first = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
        let second = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
        #expect(host.show(pane: "General", simpleMode: false))
        host.appWindowOpened(first)
        host.appWindowOpened(second)
        try await Task.sleep(for: .milliseconds(50))
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: first)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!child.receivedMessages.contains(.shownInApp), "The earlier window no longer counts")
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: second)
        #expect(await settingsLinkWait { child.receivedMessages.contains(.shownInApp) })
        #expect(child.receivedMessages.count { $0 == .shownInApp } == 1)
    }

    @Test("Once the process closes its end, nothing more is sent to it")
    func closedEndStopsSending() async throws {
        let host = host()
        #expect(host.show(pane: "General", simpleMode: false))
        let launched = try #require(child.launches.first)
        try launched.fromChild.fileHandleForWriting.close()
        #expect(await settingsLinkWait { !host.isLinked })
        #expect(host.show(pane: "Privacy", simpleMode: false))
        try await Task.sleep(for: .milliseconds(100))
        #expect(!child.receivedMessages.contains(.show(pane: "Privacy")))
    }

    @Test("Exit 77 before first message falls back to in-app for all ordered deduplicated targets and latches")
    func exit77BeforeFirstMessageFallsBackToInAppWindowOnceAndLatches() async throws {
        let host = host()
        #expect(host.show(pane: SettingsProcessRoute.permissions, simpleMode: false))
        #expect(host.show(pane: "General", simpleMode: false))
        #expect(host.show(pane: SettingsProcessRoute.permissions, simpleMode: false))
        #expect(host.show(pane: SettingsProcessRoute.whatsNew, simpleMode: false))
        #expect(child.launches.count == 1)

        try #require(child.launches.first).onEnd(EX_NOPERM)
        #expect(await settingsLinkWait { calls.openedInApp.count == 3 })
        #expect(calls.openedInApp == [SettingsProcessRoute.permissions, "General", SettingsProcessRoute.whatsNew])

        // Once latched, subsequent opens return false immediately without spawning another doomed child.
        #expect(!host.show(pane: "About", simpleMode: false))
        #expect(!host.show(pane: SettingsProcessRoute.welcomeAgain, simpleMode: false))
        #expect(child.launches.count == 1)
    }

    @Test("Back-to-back opens across an unconfirmed child exit 77 preserve earlier pending targets")
    func backToBackOpenAcrossUnconfirmedExit77PreservesAllPendingTargets() async throws {
        let host = host()
        #expect(host.show(pane: SettingsProcessRoute.permissions, simpleMode: false))
        // Child #1 stops before its ended task runs; a second request starts Child #2 once Child #1's link drains.
        child.isRunning = false
        #expect(host.show(pane: "General", simpleMode: false))
        try child.launches[0].fromChild.fileHandleForWriting.close()
        #expect(await settingsLinkWait { child.launches.count == 2 })

        // Each unconfirmed generation's exit 77 replays its own pending targets once.
        child.launches[0].onEnd(EX_NOPERM)
        #expect(await settingsLinkWait { calls.openedInApp == [SettingsProcessRoute.permissions] })

        child.launches[1].onEnd(EX_NOPERM)
        #expect(await settingsLinkWait { calls.openedInApp == [SettingsProcessRoute.permissions, "General"] })
        #expect(!host.show(pane: "About", simpleMode: false))
        #expect(child.launches.count == 2)
    }

    @Test("Exit 77 followed by a throwing replacement launch still opens each pending target in-app once and latches")
    func exit77FailedReplacementLaunchStillOpensFirstPendingTargetAndLatches() async throws {
        let host = host()
        #expect(host.show(pane: SettingsProcessRoute.permissions, simpleMode: false))
        // Child #1 dies with 77 before its ended task fires, then General arrives; once Child #1's link drains,
        // launching Child #2 throws and the host opens General in the app itself.
        child.isRunning = false
        child.failsToLaunch = true
        #expect(host.show(pane: "General", simpleMode: false), "the open waits for the stopped child's drain")
        try child.launches[0].fromChild.fileHandleForWriting.close()
        #expect(await settingsLinkWait { calls.openedInApp == ["General"] })
        #expect(child.launches.count == 1)

        // When Child #1's exit 77 arrives afterward, Permissions opens in-app once alongside General and auth refusal latches.
        child.launches[0].onEnd(EX_NOPERM)
        #expect(await settingsLinkWait { calls.openedInApp == ["General", SettingsProcessRoute.permissions] })
        child.failsToLaunch = false
        #expect(!host.show(pane: "About", simpleMode: false), "auth refusal must stay latched after first child's exit 77")
        #expect(child.launches.count == 1)
    }

    @Test("Same pending pane across consecutive unconfirmed exit-77 generations opens only once")
    func samePaneAcrossUnconfirmedGenerationsOpensOnlyOnce() async throws {
        let host = host()
        #expect(host.show(pane: SettingsProcessRoute.permissions, simpleMode: false))
        child.isRunning = false
        #expect(host.show(pane: SettingsProcessRoute.permissions, simpleMode: false))
        try child.launches[0].fromChild.fileHandleForWriting.close()
        #expect(await settingsLinkWait { child.launches.count == 2 })

        child.launches[0].onEnd(EX_NOPERM)
        child.launches[1].onEnd(EX_NOPERM)
        #expect(await settingsLinkWait { calls.openedInApp == [SettingsProcessRoute.permissions] })
        await mainActorQueueDrained()
        #expect(calls.openedInApp.count { $0 == SettingsProcessRoute.permissions } == 1)
    }

    @Test("Same pending pane after a throwing replacement launch opens only once and still latches refusal")
    func samePaneAfterFailedReplacementLaunchOpensOnlyOnce() async throws {
        let host = host()
        #expect(host.show(pane: SettingsProcessRoute.permissions, simpleMode: false))
        child.isRunning = false
        child.failsToLaunch = true
        #expect(host.show(pane: SettingsProcessRoute.permissions, simpleMode: false))
        try child.launches[0].fromChild.fileHandleForWriting.close()
        #expect(await settingsLinkWait { calls.openedInApp == [SettingsProcessRoute.permissions] })
        child.launches[0].onEnd(EX_NOPERM)
        await mainActorQueueDrained()
        #expect(calls.openedInApp == [SettingsProcessRoute.permissions], "must not duplicate a pane the host already opened")
        child.failsToLaunch = false
        #expect(!host.show(pane: "About", simpleMode: false), "auth refusal still latches when no child is running")
    }

    @Test("Exit 77 with no running child opens once and latches against new launches")
    func exit77WithNoRunningChildOpensOnceAndLatches() async throws {
        let host = host()
        #expect(host.show(pane: SettingsProcessRoute.permissions, simpleMode: false))
        #expect(child.launches.count == 1)

        child.isRunning = false
        child.launches[0].onEnd(EX_NOPERM)
        #expect(await settingsLinkWait { calls.openedInApp == [SettingsProcessRoute.permissions] })

        #expect(!host.show(pane: "About", simpleMode: false), "latch must stop new launches after exit 77")
        #expect(child.launches.count == 1)
    }

    @Test("Exit 77 while a replacement runs opens and latches, while the running child still receives targets until it exits 77")
    func exit77WhileReplacementRunsOpensAndLatchesWhileRunningChildTakesTargets() async throws {
        let host = host()
        #expect(host.show(pane: SettingsProcessRoute.permissions, simpleMode: false)) // A
        child.isRunning = false
        #expect(host.show(pane: "General", simpleMode: false)) // B (unconfirmed), launched once A's link drains
        try child.launches[0].fromChild.fileHandleForWriting.close()
        #expect(await settingsLinkWait { child.launches.count == 2 })

        // A exits 77 while B is still running: Permissions opens at once and the latch is set.
        child.isRunning = true
        child.launches[0].onEnd(EX_NOPERM)
        #expect(await settingsLinkWait { calls.openedInApp == [SettingsProcessRoute.permissions] })

        // While B runs, show("About") routes to B (pending on B, sent over the link) with no in-app open or launch.
        #expect(host.show(pane: "About", simpleMode: false), "running child must take target before latch is checked")
        #expect(await settingsLinkWait { child.receivedMessages.contains(.show(pane: "About")) })
        #expect(calls.openedInApp == [SettingsProcessRoute.permissions])
        #expect(child.launches.count == 2)

        // Prove A's exit 77 already set the latch while B was running (before B exits): once B is no longer
        // running, show("Privacy") hits the latch instead of launching a third child.
        child.isRunning = false
        #expect(!host.show(pane: "Privacy", simpleMode: false), "A's exit 77 must latch even while a replacement runs")
        #expect(child.launches.count == 2)

        // When B then exits 77, B's pending targets (General, About) open in the app, and new launches stay latched.
        child.launches[1].onEnd(EX_NOPERM)
        #expect(await settingsLinkWait { calls.openedInApp == [SettingsProcessRoute.permissions, "General", "About"] })
        #expect(!host.show(pane: "Visibility", simpleMode: false), "latch must stay set once no child is running")
        #expect(child.launches.count == 2)
    }

    @Test("Newer generation confirming a pane resolves it across an older unconfirmed generation's later exit 77")
    func newerConfirmationResolvesPaneAcrossOlderExit77() async throws {
        let host = host()
        #expect(host.show(pane: SettingsProcessRoute.permissions, simpleMode: false)) // A
        child.isRunning = false
        #expect(host.show(pane: SettingsProcessRoute.permissions, simpleMode: false)) // B
        try child.launches[0].fromChild.fileHandleForWriting.close()
        #expect(await settingsLinkWait { child.launches.count == 2 })

        // B sends pageChanged(Permissions) before A's exit 77 is handled.
        child.isRunning = true
        child.launches[1].end.send(.pageChanged(pane: SettingsProcessRoute.permissions))
        #expect(await settingsLinkWait { calls.pagesChanged == [SettingsProcessRoute.permissions] })

        child.launches[0].onEnd(EX_NOPERM)
        await mainActorQueueDrained()
        #expect(calls.openedInApp.isEmpty, "pane confirmed by B must not reopen in-app on A's later exit 77")
    }

    @Test("A buffered frame tagged with a retired generation is ignored and does not clear the current generation's pending target")
    func bufferedFrameFromRetiredGenerationDoesNotConfirmCurrentGeneration() async throws {
        let host = host()
        #expect(host.show(pane: SettingsProcessRoute.permissions, simpleMode: false)) // A (generation 1)
        let retiredEndpoint = try #require(host.link)
        child.isRunning = false
        #expect(host.show(pane: SettingsProcessRoute.permissions, simpleMode: false)) // B (generation 2, unconfirmed)
        try child.launches[0].fromChild.fileHandleForWriting.close()
        #expect(await settingsLinkWait { child.launches.count == 2 })
        child.isRunning = true

        // Deliver a buffered pageChanged(Permissions) from retired generation 1's endpoint while generation 2 is current.
        host.receive(.pageChanged(pane: SettingsProcessRoute.permissions), from: retiredEndpoint, generation: 1)
        #expect(calls.pagesChanged.isEmpty, "frame from retired generation must be ignored")

        // B's Permissions must still be pending, so B's exit 77 opens it in the app.
        child.isRunning = false
        child.launches[1].onEnd(EX_NOPERM)
        #expect(
            await settingsLinkWait { calls.openedInApp == [SettingsProcessRoute.permissions] },
            "retired generation's buffered frame must not clear current generation's pending target"
        )
    }

    @Test("An unconfirmed child exiting with a non-77 status drops its pending target without opening or latching")
    func unconfirmedNon77ExitDropsPendingWithoutOpeningOrLatching() async throws {
        let host = host()
        #expect(host.show(pane: SettingsProcessRoute.permissions, simpleMode: false))
        #expect(child.launches.count == 1)

        child.isRunning = false
        child.launches[0].onEnd(1)
        await mainActorQueueDrained()
        #expect(calls.openedInApp.isEmpty, "non-77 exit must not open pending targets in the app")

        #expect(host.show(pane: "About", simpleMode: false), "latch must stay clear after a non-77 exit")
        try child.launches[0].fromChild.fileHandleForWriting.close()
        #expect(await settingsLinkWait { child.launches.count == 2 })
    }

    @Test("Launch failure opens only the failed target in the app without replaying an earlier generation's pending target")
    func launchFailureReturnsFalseWithoutOpeningAnythingElse() async throws {
        let host = host()
        #expect(host.show(pane: SettingsProcessRoute.permissions, simpleMode: false)) // A (pending)
        #expect(child.launches.count == 1)

        child.isRunning = false
        child.failsToLaunch = true
        // The open deferred behind A's drain fails to launch, so the host opens General itself.
        #expect(host.show(pane: "General", simpleMode: false))
        try child.launches[0].fromChild.fileHandleForWriting.close()
        #expect(await settingsLinkWait { calls.openedInApp == ["General"] })
        // With no child and no drain left, a direct launch failure returns false for the caller.
        #expect(!host.show(pane: "Privacy", simpleMode: false))
        await mainActorQueueDrained()
        #expect(calls.openedInApp == ["General"], "launch failure must not replay A's pending target")
        #expect(child.launches.count == 1)

        // A's own exit 77 later opens Permissions once.
        child.launches[0].onEnd(EX_NOPERM)
        #expect(await settingsLinkWait { calls.openedInApp == ["General", SettingsProcessRoute.permissions] })
    }

    @Test("Normal exit 0 after receiving a live message does not trigger the auth fallback or latch")
    func normalExitAfterFirstMessageDoesNotTriggerAuthFallback() async throws {
        let host = host()
        #expect(host.show(pane: "General", simpleMode: false))
        let launched = try #require(child.launches.first)
        launched.end.send(.pageChanged(pane: "General"))
        #expect(await settingsLinkWait { calls.pagesChanged == ["General"] })

        child.isRunning = false
        launched.onEnd(0)
        await mainActorQueueDrained()
        #expect(calls.openedInApp.isEmpty)
        #expect(host.show(pane: "About", simpleMode: false))
        try launched.fromChild.fileHandleForWriting.close()
        #expect(await settingsLinkWait { child.launches.count == 2 })
    }

    @Test("Exit 77 after confirmation still sets the latch without replaying any target")
    func exit77AfterConfirmationLatchesWithoutReplaying() async throws {
        let host = host()
        #expect(host.show(pane: "General", simpleMode: false))
        let launched = try #require(child.launches.first)
        launched.end.send(.pageChanged(pane: "General"))
        #expect(await settingsLinkWait { calls.pagesChanged == ["General"] })

        // Current generation confirmed (no pending entry left), then exits 77: no replay, but latch is set.
        child.isRunning = false
        launched.onEnd(EX_NOPERM)
        await mainActorQueueDrained()
        #expect(calls.openedInApp.isEmpty, "confirmed generation with no pending entry must not replay on exit 77")
        #expect(!host.show(pane: "About", simpleMode: false), "exit 77 must latch regardless of pending entry")
        #expect(child.launches.count == 1)
    }

    @Test("A stopped replacement awaiting its termination callback does not suppress the exit-77 latch")
    func stoppedReplacementAwaitingTerminationDoesNotSuppressAuthRefusalLatch() async throws {
        let host = host()
        #expect(host.show(pane: SettingsProcessRoute.permissions, simpleMode: false))
        child.isRunning = false
        #expect(host.show(pane: "General", simpleMode: false))
        try child.launches[0].fromChild.fileHandleForWriting.close()
        #expect(await settingsLinkWait { child.launches.count == 2 })

        // Child #2 has already stopped running, though its onEnd callback has not fired yet.
        child.isRunning = false
        child.launches[0].onEnd(EX_NOPERM)
        #expect(await settingsLinkWait { calls.openedInApp == [SettingsProcessRoute.permissions] })
        #expect(
            !host.show(pane: "About", simpleMode: false),
            "stopped child awaiting termination must not suppress the auth refusal latch"
        )
        #expect(child.launches.count == 2)
    }

    @Test("Immediate in-app fallback on route refusal resolves the pending target so a later exit 77 opens it only once")
    func routeRefusalImmediateFallbackResolvesPendingTargetAcrossLaterExit77() async throws {
        let host = host()
        #expect(host.show(pane: "General", simpleMode: false))
        child.isRunning = false
        // Switching to Simple Mode makes show() refuse the settings process and fall back immediately in-app.
        let shownInChild = host.show(pane: "General", simpleMode: true)
        #expect(!shownInChild)
        calls.openedInApp.append("General")

        // Late exit 77 from Gen 1 must latch auth refusal without duplicating General in-app.
        child.launches[0].onEnd(EX_NOPERM)
        await mainActorQueueDrained()
        #expect(calls.openedInApp == ["General"], "route-refused target already presented in-app must not open twice")
        #expect(!host.show(pane: "About", simpleMode: false))
    }

    @Test("An exit 77 during a stopped child's drain sends the deferred open to the app instead of a doomed launch")
    func exit77DuringDrainOpensDeferredTargetInApp() async throws {
        let host = host(drainTimeout: .seconds(60))
        #expect(host.show(pane: SettingsProcessRoute.permissions, simpleMode: false)) // A
        child.isRunning = false
        // A stopped before its end was handled: General waits for A's link to drain.
        #expect(host.show(pane: "General", simpleMode: false))
        #expect(child.launches.count == 1)

        // A's exit 77 arrives during the drain: its pending Permissions opens in the app and the latch is set.
        child.launches[0].onEnd(EX_NOPERM)
        #expect(await settingsLinkWait { calls.openedInApp == [SettingsProcessRoute.permissions] })

        // Once the drain ends, the latched host opens General in the app rather than launching a child.
        try child.launches[0].fromChild.fileHandleForWriting.close()
        #expect(await settingsLinkWait { calls.openedInApp == [SettingsProcessRoute.permissions, "General"] })
        await mainActorQueueDrained()
        #expect(child.launches.count == 1, "the deferred open must not launch a child after an exit 77")
    }

    @Test("A frame from a draining generation never confirms it, so its exit 77 still opens its pending target")
    func drainingGenerationFrameDoesNotConfirm() async throws {
        let host = host(drainTimeout: .seconds(60))
        #expect(host.show(pane: SettingsProcessRoute.permissions, simpleMode: false)) // A (generation 1)
        let drainingEndpoint = try #require(host.link)
        child.isRunning = false
        #expect(host.show(pane: "General", simpleMode: false)) // A starts draining; General waits
        #expect(host.link == nil)

        host.receive(.pageChanged(pane: SettingsProcessRoute.permissions), from: drainingEndpoint, generation: 1)
        #expect(calls.pagesChanged.isEmpty, "a draining link delivers only quit and settings notices")

        child.launches[0].onEnd(EX_NOPERM)
        #expect(
            await settingsLinkWait { calls.openedInApp == [SettingsProcessRoute.permissions] },
            "the draining generation's frame must not resolve its own pending target"
        )
        try child.launches[0].fromChild.fileHandleForWriting.close()
        #expect(await settingsLinkWait { calls.openedInApp == [SettingsProcessRoute.permissions, "General"] })
    }

    @Test("AppState.openSettingsInApp routes window targets and settings panes in-app")
    func appStateOpenSettingsInAppHandlesWindowTargets() {
        func verifyRoute(
            _ pane: String,
            expectedWindow: ThawWindowIdentifier,
            expectedReplay: Bool = false,
            expectedNav: SettingsNavigationIdentifier? = nil
        ) {
            let appState = AppState()
            var opened = [ThawWindowIdentifier]()
            appState.openSettingsInApp(pane: pane) { opened.append($0) }
            #expect(opened == [expectedWindow])
            #expect(appState.replayRequested == expectedReplay)
            if let expectedNav {
                #expect(appState.navigationState.settingsNavigationIdentifier == expectedNav)
            }
        }

        verifyRoute(SettingsProcessRoute.whatsNew, expectedWindow: .whatsNew)
        verifyRoute(SettingsProcessRoute.permissions, expectedWindow: .permissions, expectedReplay: false)
        verifyRoute(SettingsProcessRoute.welcomeAgain, expectedWindow: .permissions, expectedReplay: true)
        verifyRoute(
            SettingsNavigationIdentifier.tools.rawValue,
            expectedWindow: .settings,
            expectedNav: .tools
        )
    }

    @Test("A quit sent right before exit still reaches the app when termination wins the main-actor race")
    func quitReachesAppWhenTerminationArrivesFirst() async throws {
        let host = host(drainTimeout: .seconds(2))
        #expect(host.show(pane: "General", simpleMode: false))
        let launched = try #require(child.launches.first)

        // Simulate terminationHandler landing on MainActor before the pipe's .quit chunk is read.
        launched.onEnd(0)
        await mainActorQueueDrained()
        #expect(!host.isLinked, "no new outbound messages target the exiting child")
        #expect(calls.processEnds == 0, "teardown waits for queued pipe input to drain through EOF")

        launched.end.send(.quit)
        try launched.fromChild.fileHandleForWriting.close()

        #expect(await settingsLinkWait { calls.processEnds == 1 })
        #expect(calls.quits == 1, "the final .quit message was drained before retiring the endpoint")
    }

    @Test("A retiring settings endpoint draining to EOF delivers only quit and settingsChanged, never buffered requests")
    func drainingEndpointDropsBufferedRequestsAndCommands() async throws {
        let host = host(drainTimeout: .seconds(2))
        #expect(host.show(pane: "General", simpleMode: false))
        let launched = try #require(child.launches.first)

        // End the process first so the endpoint enters EOF drain.
        launched.onEnd(0)
        await mainActorQueueDrained()
        #expect(!host.isLinked)
        #expect(calls.processEnds == 0)
        calls.steps = []

        // Buffer a request, a command, navigation, an update check, a settings change, and a quit before EOF.
        launched.end.send(.request(id: UUID(), name: "test.request", payload: Data()))
        launched.end.send(.command(name: "test.command", payload: Data()))
        launched.end.send(.openInApp(pane: "Menu Bar Layout"))
        launched.end.send(.settingsChanged)
        launched.end.send(.quit)
        try launched.fromChild.fileHandleForWriting.close()

        #expect(await settingsLinkWait { calls.processEnds == 1 })
        #expect(calls.quits == 1, "final .quit still runs during EOF drain")
        #expect(calls.steps == ["settings", "page", "settings", "page", "store", "ended"], "final .settingsChanged runs during EOF drain before processEnded")
        #expect(calls.requests.isEmpty, "a buffered .request read during drain must never run")
        #expect(calls.commands.isEmpty, "a buffered .command read during drain must never run")
        #expect(calls.openedInApp.isEmpty)
        #expect(!child.receivedMessages.contains(where: {
            if case .reply = $0 { return true }
            return false
        }))
    }

    @Test("A terminated child whose pipe stays open still finishes teardown after the drain timeout")
    func unclosedPipeFallsBackToDrainTimeout() async throws {
        var clock = ContinuousClock.now
        let timeout = Duration.milliseconds(50)
        let sleeper = ControlledDrainSleeper()
        let host = host(drainTimeout: timeout, now: { clock }, sleepUntil: { try await sleeper.sleep(until: $0) })
        #expect(host.show(pane: "General", simpleMode: false))
        let launched = try #require(child.launches.first)
        defer { try? launched.fromChild.fileHandleForWriting.close() }
        launched.end.stopSending()

        launched.onEnd(0)
        try #require(await settingsLinkWait { !sleeper.targets.isEmpty })
        clock += timeout
        sleeper.wake()

        try #require(await settingsLinkWait { calls.processEnds == 1 })
        #expect(calls.quits == 0)
        #expect(await settingsLinkWait { !launched.end.isOpen }, "the peer must see EOF on its input")
        #expect(await waitForBrokenPipe(on: launched.fromChild.fileHandleForWriting).broken, "the peer writer must get EPIPE")
    }

    @Test("A request queued while live never starts its handler if the endpoint retires before the task enters")
    func queuedRequestBeforeRetirementNeverStartsHandler() async throws {
        let host = host(drainTimeout: .seconds(2))
        #expect(host.show(pane: "General", simpleMode: false))
        let launched = try #require(child.launches.first)

        // Retire synchronously during the same chunk turn, after `.request` queues its Task and before that Task enters.
        calls.onPageChanged = {
            host.beginRetire(generation: host.generation)
        }

        var burst = SettingsLinkMessage.request(id: UUID(), name: "test.request", payload: Data()).line
        burst.append(SettingsLinkMessage.pageChanged(pane: "retire").line)
        try launched.fromChild.fileHandleForWriting.write(contentsOf: burst)
        try launched.fromChild.fileHandleForWriting.close()

        #expect(await settingsLinkWait { calls.processEnds == 1 })
        await mainActorQueueDrained()
        #expect(calls.pagesChanged == ["retire"])
        #expect(calls.requests.isEmpty, "the queued request task must re-check origin before calling its handler")
        #expect(!child.receivedMessages.contains(where: {
            if case .reply = $0 { return true }
            return false
        }))
    }

    /// Keeps the main actor in the same turn so a queued host update cannot write to the broken pipe first.
    private func closeChildInput(_ endpoint: SettingsLinkEndpoint) throws {
        endpoint.stopReading(closeInput: true)
        let deadline = ContinuousClock.now + .seconds(5)
        while !endpoint.isInputClosed, ContinuousClock.now < deadline {
            Darwin.usleep(1_000)
        }
        try #require(endpoint.isInputClosed)
    }

    @Test("A failed write switches the link to terminal-only delivery, keeping quit and settingsChanged while dropping requests and commands")
    func failedWriteStopsRequestsWhileKeepingTerminalDelivery() async throws {
        // A clock that stands still: a stalled main actor can't run out the drain the failed write starts before Quit arrives.
        let clock = ContinuousClock.now
        let sleeper = ControlledDrainSleeper()
        let host = host(drainTimeout: .seconds(2), now: { clock }, sleepUntil: { try await sleeper.sleep(until: $0) })
        #expect(host.show(pane: "General", simpleMode: false))
        let launched = try #require(child.launches.first)

        // Close the child's read end so the next host send hits EPIPE and calls stopSending().
        try closeChildInput(launched.end)
        try #require(host.link?.acceptsRequests == true)
        host.send(status: "test.status", payload: Data("1".utf8))
        // The failed write retires the link at once (#428); it keeps reading what the process already sent.
        #expect(host.retiringLink?.isSendingClosed == true)
        #expect(host.retiringLink?.acceptsRequests == false)
        #expect(host.link == nil)
        #expect(host.retiringGeneration == 1)
        calls.reloads = 0

        // First chunk: non-terminal traffic plus a settingsChanged notice.
        launched.end.send(.request(id: UUID(), name: "test.request", payload: Data()))
        launched.end.send(.command(name: "test.command", payload: Data()))
        launched.end.send(.openInApp(pane: "Menu Bar Layout"))
        launched.end.send(.pageChanged(pane: "Privacy"))
        launched.end.send(.settingsChanged)
        #expect(await settingsLinkWait { calls.reloads >= 1 })

        // Later chunk: another request plus the final quit, before termination arrives.
        launched.end.send(.request(id: UUID(), name: "test.request", payload: Data()))
        launched.end.send(.quit)
        #expect(await settingsLinkWait { calls.quits == 1 })

        launched.onEnd(0)
        try launched.fromChild.fileHandleForWriting.close()
        #expect(await settingsLinkWait { calls.processEnds == 1 })
        #expect(calls.quits == 1)
        #expect(calls.reloads >= 2)
        #expect(calls.requests.isEmpty, "requests after a failed write must not run")
        #expect(calls.commands.isEmpty, "commands after a failed write must not run")
        #expect(calls.openedInApp.isEmpty)
        #expect(calls.pagesChanged.isEmpty)
    }

    @Test("A failed reply write invalidates subsequent requests while terminal notices still arrive in later chunks")
    func failedReplyStopsBothRequestLanes() async throws {
        let clock = ContinuousClock.now
        let sleeper = ControlledDrainSleeper()
        let host = host(drainTimeout: .seconds(2), now: { clock }, sleepUntil: { try await sleeper.sleep(until: $0) })
        #expect(host.show(pane: "General", simpleMode: false))
        let launched = try #require(child.launches.first)

        var entered = false
        calls.onGatedRequestEntered = { entered = true }
        launched.end.send(.request(id: UUID(), name: "test.gated", payload: Data()))
        #expect(await settingsLinkWait { entered && calls.gatedRequestContinuation != nil })

        // Break the host->child pipe so replying to the in-flight request fails with EPIPE.
        launched.end.stopReading(closeInput: true)
        #expect(await settingsLinkWait { launched.end.isInputClosed })
        calls.gatedRequestContinuation?.resume()
        calls.gatedRequestContinuation = nil
        #expect(await settingsLinkWait { host.retiringLink?.isSendingClosed == true })
        #expect(host.link == nil)
        calls.reloads = 0

        launched.end.send(.request(id: UUID(), name: "test.request", payload: Data()))
        launched.end.send(.command(name: "test.command", payload: Data()))
        launched.end.send(.settingsChanged)
        #expect(await settingsLinkWait { calls.reloads >= 1 })

        // Later chunk delivers .quit before termination.
        launched.end.send(.quit)
        #expect(await settingsLinkWait { calls.quits == 1 })

        launched.onEnd(0)
        try launched.fromChild.fileHandleForWriting.close()
        #expect(await settingsLinkWait { calls.processEnds == 1 })
        #expect(calls.requests == ["test.gated"], "only the request already running before EPIPE executed")
        #expect(calls.commands.isEmpty)
        #expect(calls.quits == 1)
    }

    @Test("Reopening Settings before final input still delivers Quit and drops the deferred replacement")
    func reopenBeforeFinalQuitDeliversQuit() async throws {
        let host = host(drainTimeout: .seconds(2))
        #expect(host.show(pane: "General", simpleMode: false))
        let first = try #require(child.launches.first)

        // Child stopped before its termination callback ran; reopening must drain before replacing.
        child.isRunning = false
        #expect(host.show(pane: "About", simpleMode: false))
        #expect(host.show(pane: "Privacy", simpleMode: false))
        #expect(child.launches.count == 1, "replacement waits for the old drain to finish")
        #expect(calls.processEnds == 0)

        first.end.send(.quit)
        try first.fromChild.fileHandleForWriting.close()
        #expect(await settingsLinkWait { calls.processEnds == 1 })
        #expect(calls.quits == 1, "reopening must not discard a buffered Quit")
        #expect(child.launches.count == 1, "delivering Quit drops the pending open")
        #expect(calls.openedInApp.isEmpty)
    }

    @Test("Reopening during drain still delivers Quit even when a replacement would fail to launch")
    func reopenBeforeFinalQuitWithFailingReplacementDeliversQuit() async throws {
        let host = host(drainTimeout: .seconds(2))
        #expect(host.show(pane: "General", simpleMode: false))
        let first = try #require(child.launches.first)

        first.onEnd(0)
        await mainActorQueueDrained()
        child.failsToLaunch = true
        #expect(host.show(pane: "About", simpleMode: false))
        #expect(calls.processEnds == 0)

        first.end.send(.quit)
        try first.fromChild.fileHandleForWriting.close()
        #expect(await settingsLinkWait { calls.processEnds == 1 })
        #expect(calls.quits == 1)
        #expect(child.launches.count == 1)
        #expect(calls.openedInApp.isEmpty)
    }

    @Test("Repeated opens during a drain that ends without Quit merge into one replacement launch, and fall back in-app if launch fails")
    func repeatedReopensDuringDrainMergeIntoOneLaunch() async throws {
        let host = host(drainTimeout: .seconds(2))
        #expect(host.show(pane: "General", simpleMode: false))
        let first = try #require(child.launches.first)

        first.onEnd(0)
        await mainActorQueueDrained()
        #expect(host.show(pane: "About", simpleMode: false))
        #expect(host.show(pane: "Privacy", simpleMode: false))
        #expect(child.launches.count == 1)

        try first.fromChild.fileHandleForWriting.close()
        #expect(await settingsLinkWait { child.launches.count == 2 })
        #expect(calls.processEnds == 1)
        #expect(calls.quits == 0)
        #expect(child.launches[1].arguments == ["--settings", "Privacy", "--link-version", String(SettingsLinkVersion.current)])

        // Second cycle: if the deferred replacement fails to launch, fall back to opening in-app.
        let second = child.launches[1]
        second.onEnd(0)
        await mainActorQueueDrained()
        child.failsToLaunch = true
        #expect(host.show(pane: "Tools", simpleMode: false))
        try second.fromChild.fileHandleForWriting.close()
        #expect(await settingsLinkWait { calls.openedInApp == ["Tools"] })
        #expect(calls.processEnds == 2)
        #expect(child.launches.count == 2)
    }

    @Test("A single-write 40-frame backlog on an unclosed pipe stops deterministically at the drain deadline")
    func unclosedPipeBacklogStopsAtDrainDeadline() async throws {
        var clock = ContinuousClock.now
        calls.onReloadSettings = { clock += .seconds(12) }
        let sleeper = ControlledDrainSleeper()
        let host = host(
            drainTimeout: .seconds(60),
            now: { clock },
            sleepUntil: { try await sleeper.sleep(until: $0) }
        )
        #expect(host.show(pane: "General", simpleMode: false))
        let launched = try #require(child.launches.first)
        defer { try? launched.fromChild.fileHandleForWriting.close() }
        launched.end.stopSending()

        launched.onEnd(0)
        try #require(await settingsLinkWait { !sleeper.targets.isEmpty })
        calls.reloads = 0

        // Write all 40 lines in one burst so they arrive in a single chunk without racing any wall-clock timer.
        var burst = Data()
        let line = SettingsLinkMessage.settingsChanged.line
        for _ in 0 ..< 40 {
            burst.append(line)
        }
        try launched.fromChild.fileHandleForWriting.write(contentsOf: burst)

        #expect(await settingsLinkWait { calls.processEnds == 1 || calls.reloads > 6 })
        #expect(calls.processEnds == 1)
        // 5 reloads advance the controlled clock from 0 to 60 s before frame 6 crosses the deadline, plus 1 from processEnded.
        #expect(calls.reloads == 6, "controlled deadline must stop after 5 burst reloads plus 1 processEnded reload (got \(calls.reloads))")
    }

    @Test("A backlog already readable before the drain waiter starts honors the synchronous deadline set on beginDrain")
    func backlogAlreadyReadableBeforeDrainWaiterStartsHonorsSynchronousDeadline() async throws {
        var clock = ContinuousClock.now
        calls.onReloadSettings = { clock += .seconds(12) }
        let sleeper = ControlledDrainSleeper()
        let host = host(
            drainTimeout: .seconds(60),
            now: { clock },
            sleepUntil: { try await sleeper.sleep(until: $0) }
        )
        #expect(host.show(pane: "General", simpleMode: false))
        let launched = try #require(child.launches.first)
        defer { try? launched.fromChild.fileHandleForWriting.close() }
        launched.end.stopSending()

        // Preload a 40-line burst and wait until the background reader has read and accounted for all burst bytes
        // before calling beginRetire. The reader accounts for the bytes just before yielding the chunk, so either
        // the consumer or drainInput may start first; exact reloads == 4 catches M1k in both orders (41 if the
        // consumer runs first with no deadline, or 6 if drainInput anchors late after the 24 s clock advance).
        var burst = Data()
        let line = SettingsLinkMessage.settingsChanged.line
        for _ in 0 ..< 40 {
            burst.append(line)
        }
        try launched.fromChild.fileHandleForWriting.write(contentsOf: burst)
        let queueDeadline = ContinuousClock.now + .seconds(5)
        while (host.link?.queuedInputByteCount ?? 0) < burst.count, ContinuousClock.now < queueDeadline {
            Darwin.usleep(1_000)
        }
        #expect((host.link?.queuedInputByteCount ?? 0) == burst.count)

        host.beginRetire(generation: host.generation)
        // Advance the controlled clock right after beginDrain anchored the 60 s deadline, before drainInput runs.
        clock += .seconds(24)

        #expect(await settingsLinkWait { calls.processEnds == 1 || calls.reloads > 4 })
        #expect(calls.processEnds == 1)
        // Only 36 s remained (3 burst reloads at 24/36/48 s), plus 1 reload from processEnded = 4 total; never all 40.
        #expect(calls.reloads == 4, "synchronous deadline must deliver exactly 3 burst reloads plus 1 processEnded reload (got \(calls.reloads))")
    }

    @Test("A terminal Quit decoded before the deadline is delivered even when the next frame crosses the deadline")
    func terminalQuitDecodedInTimeIsDeliveredEvenWhenNextFrameCrossesDeadline() async throws {
        var clock = ContinuousClock.now
        let sleeper = ControlledDrainSleeper()
        calls.onQuit = { clock += .seconds(61) }
        let host = host(
            drainTimeout: .seconds(60),
            now: { clock },
            sleepUntil: { try await sleeper.sleep(until: $0) }
        )
        #expect(host.show(pane: "General", simpleMode: false))
        let launched = try #require(child.launches.first)
        defer { try? launched.fromChild.fileHandleForWriting.close() }
        // Disable the fake child's defaults observer so no stray .settingsChanged arrives.
        launched.end.stopSending()

        launched.onEnd(0)
        try #require(await settingsLinkWait { !sleeper.targets.isEmpty })
        calls.reloads = 0

        // Single chunk: valid .quit decoded before deadline (advances controlled clock past 60 s),
        // followed by .settingsChanged after the deadline.
        var burst = Data()
        burst.append(SettingsLinkMessage.quit.line)
        burst.append(SettingsLinkMessage.settingsChanged.line)
        try launched.fromChild.fileHandleForWriting.write(contentsOf: burst)

        #expect(await settingsLinkWait { calls.processEnds == 1 })
        #expect(calls.quits == 1, "a Quit decoded before the deadline must be delivered immediately, never dropped")
        #expect(calls.reloads == 1, "only processEnded's reload runs; the trailing frame past the deadline is dropped")
    }

    @Test("Queue overflow disconnects the failed transport so the child writer unwinds and the next open launches a fresh process")
    func queueOverflowDisconnectsTransportAndNextOpenLaunchesFreshChild() async throws {
        let host = host(maximumQueuedInputBytes: 64)
        #expect(host.show(pane: "General", simpleMode: false))
        let first = try #require(child.launches.first)

        // Flood past the 64-byte ceiling in one write while child.isRunning is still true.
        let flood = Data(repeating: 0x78, count: 256)
        try first.fromChild.fileHandleForWriting.write(contentsOf: flood)

        #expect(await settingsLinkWait { calls.processEnds == 1 })
        #expect(!host.isLinked, "overflow must close and clear the link")

        // The host closed its read end on overflow, so a further write from the child gets EPIPE instead of blocking.
        let pipeProbe = await waitForBrokenPipe(on: first.fromChild.fileHandleForWriting)
        #expect(pipeProbe.broken, "closing the read handle on overflow must fail a child write with EPIPE (wrote \(pipeProbe.wrote), errno \(pipeProbe.writeError))")

        // Even while child.isRunning still reports true, show() must not reuse the disconnected child.
        #expect(host.show(pane: "About", simpleMode: false))
        try #require(child.launches.count == 2, "next open must launch a replacement instead of stranding")
        #expect(child.launches[1].arguments == ["--settings", "About", "--link-version", String(SettingsLinkVersion.current)])
    }

    @Test("Overflow detected by the reader before the consumer runs makes show defer without writing into the dying link")
    func overflowDetectedBeforeConsumerRunsDefersShowWithoutWritingToDyingLink() async throws {
        let host = host(maximumQueuedInputBytes: 64)
        #expect(host.show(pane: "General", simpleMode: false))
        let first = try #require(child.launches.first)

        // Flood past 64 bytes and spin on the main actor until the background reader sets didOverflow,
        // so the consumer task has not yet handled the queued .overflow event.
        let flood = Data(repeating: 0x78, count: 256)
        try first.fromChild.fileHandleForWriting.write(contentsOf: flood)
        let detectDeadline = ContinuousClock.now + .seconds(5)
        while host.link?.didOverflow != true, ContinuousClock.now < detectDeadline {
            Darwin.usleep(1_000)
        }
        #expect(host.link?.didOverflow == true, "overflow must be visible synchronously once the reader detects it")
        #expect(host.link?.acceptsRequests == false, "an overflowed link must immediately stop accepting reuse")

        // Calling show() before .overflow is consumed must retire and defer rather than writing .show into the dying link.
        #expect(host.show(pane: "About", simpleMode: false))
        #expect(host.retiringGeneration != nil, "show() must retire an overflowed link instead of reusing it")
        #expect(child.launches.count == 1)

        #expect(await settingsLinkWait(timeout: .seconds(5)) { child.launches.count == 2 && !first.end.isOpen })
        #expect(calls.processEnds == 1)
        let replacement = try #require(child.launches.count == 2 ? child.launches[1] : nil)
        #expect(replacement.arguments == ["--settings", "About", "--link-version", String(SettingsLinkVersion.current)])
        #expect(!child.receivedMessages.contains(.show(pane: "About")), "show() must never write .show into an overflowed link")

        let pipeProbe = await waitForBrokenPipe(on: first.fromChild.fileHandleForWriting)
        #expect(pipeProbe.broken, "retiring an overflowed link must still disconnect its pipes (wrote \(pipeProbe.wrote), errno \(pipeProbe.writeError))")
    }

    @Test("Deadline closure disconnects an overflowed host link before its overflow marker is consumed")
    func deadlineCloseDisconnectsOverflowedLinkBeforeMarkerIsRead() async throws {
        var clock = ContinuousClock.now
        let sleeper = ControlledDrainSleeper()
        calls.onReloadSettings = { clock += .seconds(61) }
        let host = host(
            drainTimeout: .seconds(60),
            maximumQueuedInputBytes: 256,
            now: { clock },
            sleepUntil: { try await sleeper.sleep(until: $0) }
        )
        #expect(host.show(pane: "General", simpleMode: false))
        let first = try #require(child.launches.first)
        first.end.stopSending()

        // Queue three frames under the 256-byte ceiling first, then overflow on the next write
        // so the consumer hits the drain deadline on frame 1 and closes before reaching .overflow.
        var threeFrames = Data()
        let line = SettingsLinkMessage.settingsChanged.line
        for _ in 0 ..< 3 {
            threeFrames.append(line)
        }
        try first.fromChild.fileHandleForWriting.write(contentsOf: threeFrames)
        let queueDeadline = ContinuousClock.now + .seconds(5)
        while (host.link?.queuedInputByteCount ?? 0) < threeFrames.count, ContinuousClock.now < queueDeadline {
            Darwin.usleep(1_000)
        }
        #expect((host.link?.queuedInputByteCount ?? 0) == threeFrames.count)

        let overflowPayload = Data(repeating: 0x78, count: 300)
        try first.fromChild.fileHandleForWriting.write(contentsOf: overflowPayload)
        let overflowDeadline = ContinuousClock.now + .seconds(5)
        while host.link?.didOverflow != true, ContinuousClock.now < overflowDeadline {
            Darwin.usleep(1_000)
        }
        #expect(host.link?.didOverflow == true)

        #expect(host.show(pane: "About", simpleMode: false))
        #expect(await settingsLinkWait(timeout: .seconds(5)) { child.launches.count == 2 })
        #expect(calls.processEnds == 1)
        try #require(child.launches.count == 2)
        #expect(child.launches[1].arguments == ["--settings", "About", "--link-version", String(SettingsLinkVersion.current)])

        let pipeProbe = await waitForBrokenPipe(on: first.fromChild.fileHandleForWriting)
        #expect(pipeProbe.broken, "deadline close on host link must disconnect pipes so child writes get EPIPE (wrote \(pipeProbe.wrote), errno \(pipeProbe.writeError))")
    }

    @Test("A closed link with a running child launches a replacement on show instead of stranding")
    func closedLinkWithRunningChildLaunchesReplacementOnShow() async throws {
        let host = host()
        #expect(host.show(pane: "General", simpleMode: false))
        let first = try #require(child.launches.first)

        // Child stays running, but its output pipe closes so host.link becomes nil.
        try first.fromChild.fileHandleForWriting.close()
        #expect(await settingsLinkWait { !host.isLinked })
        #expect(child.isRunning)

        #expect(host.show(pane: "About", simpleMode: false))
        try #require(child.launches.count == 2, "show() must launch a replacement when the link is gone even if child.isRunning is true")
        #expect(child.launches[1].arguments == ["--settings", "About", "--link-version", String(SettingsLinkVersion.current)])
        #expect(calls.processEnds == 1)
    }

    @Test("A failed send during show while the child still runs retires, drains, and defers replacement until drain finishes")
    func failedSendDuringShowDefersReplacementUntilDrainCompletes() async throws {
        let host = host(drainTimeout: .seconds(2))
        #expect(host.show(pane: "General", simpleMode: false))
        let first = try #require(child.launches.first)

        // Break the host->child pipe while child.isRunning stays true so link.send(.show) fails with EPIPE.
        try closeChildInput(first.end)
        try #require(host.link?.acceptsRequests == true)
        #expect(child.isRunning)

        #expect(host.show(pane: "About", simpleMode: false))
        #expect(child.launches.count == 1, "replacement must wait while the failed link drains")
        #expect(calls.processEnds == 0)

        try first.fromChild.fileHandleForWriting.close()
        #expect(await settingsLinkWait(timeout: .seconds(5)) { child.launches.count == 2 })
        try #require(child.launches.count == 2)
        #expect(child.launches[1].arguments == ["--settings", "About", "--link-version", String(SettingsLinkVersion.current)])
        #expect(calls.processEnds == 1)
    }

    @Test("A Quit delivered on the active route before EOF and termination prevents a reopen race from launching a replacement")
    func activeRouteQuitPreventsReplacementDuringExitRace() async throws {
        let host = host(drainTimeout: .seconds(2))
        #expect(host.show(pane: "General", simpleMode: false))
        let first = try #require(child.launches.first)

        // Deliver .quit while the link is still active, before EOF and before onEnd(0).
        first.end.send(.quit)
        #expect(await settingsLinkWait { calls.quits == 1 })

        // Child stops and a reopen arrives before EOF and before onEnd(0).
        child.isRunning = false
        #expect(host.show(pane: "About", simpleMode: false))
        try first.fromChild.fileHandleForWriting.close()
        first.onEnd(0)

        #expect(await settingsLinkWait { calls.processEnds == 1 })
        #expect(child.launches.count == 1, "active-route Quit must prevent launching a replacement after EOF")
        #expect(calls.openedInApp.isEmpty)

        // Even after retirement finishes while termination is still pending (.terminateLater), no replacement launches.
        #expect(host.show(pane: "Privacy", simpleMode: false))
        #expect(child.launches.count == 1)
        #expect(calls.openedInApp.isEmpty)
    }

    @Test("Startup recovery bypasses a running Settings child whose link has closed", .scratchDefaults)
    func startupRecoveryIgnoresDisconnectedSettingsChild() async throws {
        let host = host()
        let app = AppState.$settingsProcessHostForTesting.withValue(host) {
            let app = AppState()
            _ = app.settingsProcessHost
            return app
        }
        #expect(app.settingsProcessHost === host)
        #expect(host.show(pane: "General", simpleMode: false))
        let launched = try #require(child.launches.first)
        try launched.fromChild.fileHandleForWriting.close()
        try #require(await settingsLinkWait { !host.isLinked })
        #expect(child.isRunning)
        app.pendingAccessRecovery = true
        let launches = AppState.LaunchRecord()
        AppState.$launchesForTesting.withValue(launches) {
            #expect(!app.showsInSettingsProcess(.permissions, isOpenHere: false))
            app.openPermissionsWindowOnce()
            app.openPermissionsWindowOnce()
            #expect(launches.permissionsWindowRequests == [false])
            #expect(!app.accessRecoveryWindowOpened, "an open request is not window visibility")
            app.updatePermissionsWindowVisibility(true)
            #expect(app.accessRecoveryWindowOpened)
            app.updatePermissionsWindowVisibility(false)
            #expect(!app.accessRecoveryWindowOpened)
            #expect(launches.permissionsWindowRequests == [false, false], "reopen locally if the visible surface is lost")
            app.pendingAccessRecovery = false
            app.updatePermissionsWindowVisibility(true)
            app.updatePermissionsWindowVisibility(false)
            #expect(launches.permissionsWindowRequests.count == 2, "after acknowledgement the window may close")
        }
        #expect(child.launches.count == 1)
    }

}
