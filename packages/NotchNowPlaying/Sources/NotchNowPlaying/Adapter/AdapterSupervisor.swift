//
//  AdapterSupervisor.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation
import NotchCoreUI

/// Runs a work item after a delay on the main actor and returns a way to cancel it.
public typealias AdapterSchedule = @MainActor (Duration, @escaping @MainActor () -> Void) -> AdapterCancel
/// Cancels scheduled work. Calling it after the work ran does nothing.
public typealias AdapterCancel = @MainActor () -> Void

/// Keeps one MediaRemote adapter child running while Now Playing wants it (ADR 0016 §4).
///
/// - Nothing runs before `start()`, and `stop()` ends the child.
/// - Before each launch the code check runs; a failed check is a failed try.
/// - System sleep ends the child without counting a failure; wake starts it again.
/// - A child that can't start, or ends while wanted, is a failed try. Tries are retried
///   after 1, 2, 4 and 8 s, and the fifth failure in a row gives up until the next
///   `start()`. Ten minutes without interruption after the first response clears the count.
@MainActor
public final class AdapterSupervisor {
    public enum State: Equatable, Sendable {
        case idle
        case running(pid_t)
        case waitingToRetry(Duration)
        /// Stopped for system sleep.
        case suspended
        /// Five tries in a row failed. Nothing runs until the module is switched off and on
        /// or the app restarts; the error is logged, and Now Playing takes its scripted route
        /// to Music and Spotify.
        case gaveUp
    }

    /// The waits before the second to fifth tries.
    public static let retryDelays: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8)]
    /// Tries in a row before giving up.
    public static var maxTries: Int { retryDelays.count + 1 }
    /// How long a child must run after answering startup to clear the failure count.
    public static let healthyRun: Duration = .seconds(600)
    /// How long a child has to answer startup before it is stopped.
    public static let startupTimeout: Duration = .seconds(10)
    /// Standard error lines logged per launch.
    public static let diagnosticsPerLaunch = 5

    public private(set) var state: State = .idle {
        didSet {
            if state != oldValue {
                onStateChange?(state)
            }
        }
    }

    /// Tries in a row that failed.
    public private(set) var failures = 0
    /// Standard output lines dropped for being over the limit, since `start()`.
    public private(set) var droppedLines = 0
    /// Each line the adapter prints, on the main actor.
    public var onLine: ((Data) -> Void)?
    /// The playback consumer is separate from the raw diagnostic observer.
    var onEnvelope: ((AdapterStreamDecoder.Envelope) -> Void)?
    /// A line was dropped. Now Playing forgets what the stream said until its next track
    /// change; restarting the stream could loop when the full line itself is over the limit.
    public var onDroppedLine: (() -> Void)?
    public var onStateChange: ((State) -> Void)?
    public var log: (NotchLogLevel, String) -> Void = { _, _ in }

    private let command: AdapterCommand
    private let launcher: any AdapterLaunching
    private let schedule: AdapterSchedule
    private let codeCheck: AdapterCodeCheck
    private let monotonicNow: @Sendable () -> ContinuousClock.Instant
    var launchGate: AdapterStreamGate?
    private var cancelLaunch: AdapterCancel?
    private var child: (any AdapterChild)?
    /// Bumped by each launch and stop, so a stale event, retry or healthy timer is ignored.
    private var generation = 0
    private var wanted = false
    private var asleep = false
    private var cancelRetry: AdapterCancel?
    private var cancelHealthy: AdapterCancel?
    private enum Startup {
        case awaiting(ContinuousClock.Instant)
        case answered
        case stoppingForTimeout
    }
    private var startup: Startup?
    private var cancelStartup: AdapterCancel?
    private var stoppedWhileReapingTimeout = false
    private var retryAfterWake: Duration?
    private var diagnosticsLogged = 0
    /// The last error line's length, and whether it was logged. Only its length is kept.
    private var lastDiagnostic: (bytes: Int, logged: Bool)?

    public init(
        command: AdapterCommand,
        codeCheck: AdapterCodeCheck,
        launcher: any AdapterLaunching = PosixAdapterLauncher(),
        schedule: @escaping AdapterSchedule = AdapterSupervisor.afterDelay,
        monotonicNow: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) {
        self.command = command
        self.codeCheck = codeCheck
        self.launcher = launcher
        self.schedule = schedule
        self.monotonicNow = monotonicNow
    }

    /// Starts the adapter now, or at wake if the system is going to sleep.
    public func start() {
        guard !wanted else { return }
        wanted = true
        failures = 0
        droppedLines = 0
        if asleep {
            state = .suspended
        } else if child == nil {
            launch()
        }
    }

    /// Ends the adapter and any pending retry.
    public func stop() {
        guard wanted else { return }
        wanted = false
        if case .stoppingForTimeout = startup { stoppedWhileReapingTimeout = true }
        retryAfterWake = nil
        endChild(reason: "stopped")
        failures = 0
        state = .idle
    }

    /// Ends the adapter for sleep. Doesn't count as a failure.
    public func systemWillSleep() {
        asleep = true
        guard wanted, state != .gaveUp else { return }
        endChild(reason: "stopped for sleep")
        state = .suspended
    }

    /// Starts the adapter again if sleep stopped it.
    public func systemDidWake() {
        asleep = false
        guard wanted, state == .suspended, child == nil else { return }
        if let delay = retryAfterWake {
            retryAfterWake = nil
            scheduleRetry(after: delay)
        } else {
            launch()
        }
    }

    private func endChild(reason: String) {
        cancelLaunch?()
        cancelLaunch = nil
        cancelRetry?()
        cancelRetry = nil
        cancelHealthy?()
        cancelHealthy = nil
        cancelStartup?()
        cancelStartup = nil
        // The timed-out child still owns this generation until its reaper calls back.
        if case .stoppingForTimeout = startup { return }
        startup = nil
        generation += 1
        if let child {
            child.stop()
            log(.notice, "adapter \(reason), pid \(child.pid)")
        }
        child = nil
    }

    private func launch() {
        guard wanted, !asleep, child == nil, cancelLaunch == nil else { return }
        guard let launchGate else {
            launch(releasing: {})
            return
        }
        let requestedGeneration = generation
        cancelLaunch = launchGate.acquire { [weak self] release in
            guard let self, self.generation == requestedGeneration else { release(); return }
            self.cancelLaunch = nil
            guard self.wanted, !self.asleep, self.child == nil else { release(); return }
            self.launch(releasing: release)
        }
    }

    private func launch(releasing release: @escaping @MainActor @Sendable () -> Void) {
        generation += 1
        let hop = MainActorHop(supervisor: self, launch: generation)
        diagnosticsLogged = 0
        lastDiagnostic = nil
        do {
            try codeCheck(command)
        } catch {
            log(.error, "adapter code check failed: \(error)")
            failed()
            release()
            return
        }
        if !codeCheck.isSkipped {
            log(.notice, "adapter code check passed (\(codeCheck.summary))")
        }
        do {
            let launched = try launcher.launch(command, events: events(using: hop, releasing: release))
            child = launched
            startup = .awaiting(monotonicNow().advanced(by: Self.startupTimeout))
            cancelStartup = schedule(Self.startupTimeout) {
                // A complete line already submitted by the reader gets its turn first.
                hop { $0.startupExpired() }
            }
            state = .running(launched.pid)
            log(.notice, "adapter started, pid \(launched.pid)")
        } catch {
            log(.error, "adapter didn't start: \(error)")
            failed()
            release()
        }
    }

    private func childExited(_ exit: AdapterExit) {
        guard child != nil else { return }
        let wasStopped = stoppedWhileReapingTimeout
        let timedOut = if case .stoppingForTimeout = startup { true } else { false }
        startup = nil
        stoppedWhileReapingTimeout = false
        child = nil
        // Anything the old child still prints, after the readers' 1 s cap, is dropped.
        generation += 1
        cancelHealthy?()
        cancelHealthy = nil
        cancelStartup?()
        cancelStartup = nil
        if wasStopped {
            if wanted, !asleep { launch() }
            return
        }
        if let last = lastDiagnostic, !last.logged {
            log(.warning, "adapter's last error line: \(Self.describeDiagnostic(bytes: last.bytes))")
        }
        if !timedOut { log(.warning, "adapter ended unexpectedly (\(exit))") }
        failed()
    }

    private func failed() {
        failures += 1
        guard failures < Self.maxTries else {
            state = .gaveUp
            log(.error, "adapter gave up after \(failures) failed tries in a row")
            return
        }
        let delay = Self.retryDelays[failures - 1]
        if asleep {
            retryAfterWake = delay
            state = .suspended
        } else {
            scheduleRetry(after: delay)
        }
    }

    private func scheduleRetry(after delay: Duration) {
        state = .waitingToRetry(delay)
        let current = generation
        cancelRetry = schedule(delay) { [weak self] in
            guard let self, current == generation, wanted, !asleep else { return }
            cancelRetry = nil
            launch()
        }
    }

    private func acceptsPlayback(at receipt: ContinuousClock.Instant) -> Bool {
        switch startup {
        case let .awaiting(cutoff): receipt <= cutoff
        case .answered: true
        case .stoppingForTimeout, nil: false
        }
    }

    private func receive(_ line: Data, at receipt: ContinuousClock.Instant) {
        guard acceptsPlayback(at: receipt) else { return }
        let envelope = AdapterStreamDecoder.Envelope(line)
        if envelope?.diff == false { startupAnswered() }
        let launch = generation
        onLine?(line)
        if let envelope, launch == generation { onEnvelope?(envelope) }
    }

    private func startupAnswered() {
        guard case .awaiting = startup else { return }
        startup = .answered
        cancelStartup?()
        cancelStartup = nil
        let launch = generation
        cancelHealthy = schedule(Self.healthyRun) { [weak self] in
            guard let self, launch == generation, case .answered = startup else { return }
            cancelHealthy = nil
            failures = 0
        }
    }

    private func startupExpired() {
        guard case .awaiting = startup, let child else { return }
        cancelStartup = nil
        startup = .stoppingForTimeout
        log(.warning, "adapter did not answer within the startup deadline")
        child.stop()
    }

    private func dropLine(at receipt: ContinuousClock.Instant) {
        guard acceptsPlayback(at: receipt) else { return }
        startupAnswered()
        droppedLines += 1
        log(.warning, "adapter printed a line over the limit; it was dropped")
        onDroppedLine?()
    }
}

extension AdapterSupervisor {
    /// The child's events, moved to the main actor in order and tagged with its launch.
    private func events(using hop: MainActorHop, releasing release: @escaping @MainActor @Sendable () -> Void) -> AdapterChildEvents {
        let now = monotonicNow
        return AdapterChildEvents(
            line: { line in
                hop.submit {
                    let receipt = now()
                    return { $0.receive(line, at: receipt) }
                }
            },
            droppedLine: {
                hop.submit {
                    let receipt = now()
                    return { $0.dropLine(at: receipt) }
                }
            },
            diagnostic: { text in hop { $0.diagnose(text) } },
            exit: { exit in hop.submit({ { $0.childExited(exit) } }, after: release) }
        )
    }

    /// Runs `work` if `launch` is still the current one.
    func ifCurrent(_ launch: Int, _ work: (AdapterSupervisor) -> Void) {
        guard launch == generation else { return }
        work(self)
    }

    /// An error line is logged by length only: the vendored adapter prints raw values in its
    /// errors, which can include what plays, and Rebrab's logs can be public.
    private func diagnose(_ text: String) {
        let logs = diagnosticsLogged < Self.diagnosticsPerLaunch
        lastDiagnostic = (text.utf8.count, logs)
        guard logs else { return }
        diagnosticsLogged += 1
        log(.warning, "adapter: \(Self.describeDiagnostic(bytes: text.utf8.count))")
    }

    static func describeDiagnostic(bytes: Int) -> String {
        "an error line of \(bytes) bytes"
    }

    /// The default schedule: a main-actor task that sleeps.
    public static func afterDelay(_ delay: Duration, _ work: @escaping @MainActor () -> Void) -> AdapterCancel {
        let task = Task { @MainActor in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            work()
        }
        return { task.cancel() }
    }
}
