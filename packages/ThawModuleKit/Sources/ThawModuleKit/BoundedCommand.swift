//
//  BoundedCommand.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation
import os

/// Runs one program for a trigger or widget (ADR 0008): its own process group,
/// a timeout on a monotonic clock, a cap on what it can
/// print, a clean environment and signal state, and the child always waited for. A run that is
/// cancelled, whether by a deleted widget, a hidden module or the module quitting, kills the whole group.
///
/// A process group is never signalled once its leader may have been reaped, because the system may
/// give the number to something else. The leader is waited for without being reaped (`WNOWAIT`), the
/// group is killed while the leader still holds the number, the run is taken out of the registry, and
/// only then is the leader reaped.
public enum BoundedCommand {
    /// What a run may print, plus one byte to tell that it printed too much.
    public static let outputLimit = 64 * 1024
    /// How long a program is given to leave after being asked to (SIGTERM) before it is killed.
    static let graceAfterTerm: Duration = .milliseconds(200)

    /// The program's output, or nil when it can't start, runs past the timeout, prints more than the
    /// limit, exits with an error or is cancelled.
    public static func run(_ arguments: [String], timeout: TimeInterval, outputLimit: Int = Self.outputLimit) async -> String? {
        await run(arguments, timeout: timeout, outputLimit: outputLimit, afterSpawn: {})
    }

    /// Pauses a suspended child before registration in tests.
    @_spi(Testing) public static func run(
        _ arguments: [String],
        timeout: TimeInterval,
        outputLimit: Int = Self.outputLimit,
        afterSpawn: @escaping @Sendable () -> Void
    ) async -> String? {
        let run = Run()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(returning: collect(arguments, timeout: timeout, limit: outputLimit, run: run, afterSpawn: afterSpawn))
                }
            }
        } onCancel: {
            run.cancel()
        }
    }

    /// Kills every outstanding group and prevents future spawns. A suspended spawn holds this lock
    /// until registered, so shutdown cannot leave an unregistered child behind.
    public static func terminateAll() {
        shutdown.withLock { $0 = true }
        registry.withLock { state in
            for group in state.groups.keys { Darwin.kill(-group, SIGKILL) }
        }
    }

    /// Installs the process-wide SIGTERM cleanup used by modules that run commands.
    public static func stopOnSIGTERM() -> DispatchSourceSignal {
        Darwin.signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            terminateAll()
            exit(0)
        }
        source.resume()
        return source
    }

    /// How many process groups are running now, for tests.
    @_spi(Testing) public static var runningCount: Int {
        registry.withLock { $0.groups.count }
    }

    @_spi(Testing) public static func makePipeForTesting() -> (read: Int32, write: Int32)? { makePipe() }

    /// Lets runs start again after `terminateAll()`, for tests.
    @_spi(Testing) public static func resumeForTesting() {
        shutdown.withLock { $0 = false }
    }

    private struct State {
        var groups: [pid_t: Run] = [:]
    }

    private static let registry = OSAllocatedUnfairLock(initialState: State())
    private static let shutdown = OSAllocatedUnfairLock(initialState: false)

    @_spi(Testing) public static var isStopping: Bool { shutdown.withLock { $0 } }

    /// One run's cancel flag and process group, shared between the task that started it and the thread
    /// that waits for it.
    private final class Run: @unchecked Sendable {
        private let state = OSAllocatedUnfairLock(initialState: (cancelled: false, group: pid_t(0)))

        func cancel() {
            let group = state.withLock { state -> pid_t in
                state.cancelled = true
                return state.group
            }
            // The group is signalled only while the registry still lists it, which is until the leader
            // has been waited for and before it is reaped.
            if group > 0 { BoundedCommand.signal(group: group, SIGKILL, run: self) }
        }

        var isCancelled: Bool {
            state.withLock { $0.cancelled }
        }

        func resumeIfActive(_ group: pid_t) -> Bool {
            state.withLock { state in
                state.group = group
                guard !state.cancelled else { return false }
                return Darwin.kill(-group, SIGCONT) == 0
            }
        }

        /// Forgets the group so a late cancel signals nothing.
        func finished() {
            state.withLock { $0.group = 0 }
        }
    }

    /// Signals the group only while it belongs to this run. A late cancel must not reach a reused PID.
    private static func signal(group: pid_t, _ signal: Int32, run: Run) {
        registry.withLock { state in
            if state.groups[group] === run { Darwin.kill(-group, signal) }
        }
    }

    private static func collect(
        _ arguments: [String], timeout: TimeInterval, limit: Int, run: Run, afterSpawn: @Sendable () -> Void
    ) -> String? {
        guard !arguments.isEmpty, !run.isCancelled, let (readEnd, writeEnd) = makePipe() else { return nil }
        defer { close(readEnd) }
        let spawned = registry.withLock { state -> pid_t? in
            guard !isStopping, !run.isCancelled, let pid = spawn(arguments, standardOutput: writeEnd) else { return nil }
            afterSpawn()
            state.groups[pid] = run
            return pid
        }
        close(writeEnd)
        guard let pid = spawned else { return nil }
        let resumed = registry.withLock { _ in
            shutdown.withLock { stopping in !stopping && run.resumeIfActive(pid) }
        }
        if !resumed { signal(group: pid, SIGKILL, run: run) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
        let (output, overflowed, reachedEnd) = readOutput(from: readEnd, until: deadline, limit: limit, run: run)
        // A program that closed its output early is still given the rest of the time to exit.
        let exited = !overflowed && !run.isCancelled && waitForExit(pid, until: deadline)
        if !exited { stop(group: pid, run: run) }
        let clean = exited && exitedCleanly(pid)
        // The leader still holds the number: kill what it left behind, then take the run out of the registry
        // and reap, so the number can't be signalled once it is free to be reused.
        signal(group: pid, SIGKILL, run: run)
        run.finished()
        registry.withLock { _ = $0.groups.removeValue(forKey: pid) }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1, errno == EINTR {}
        // Success is a clean exit and the whole of the output: a program that left before its output ended, or that
        // a child still holds the pipe of, gave a part of it.
        guard clean, reachedEnd, !overflowed, !run.isCancelled, resumed else { return nil }
        return String(bytes: output, encoding: .utf8)
    }

    /// Asks the group to stop, gives it a moment, and kills it. Returns with the leader exited (still unreaped).
    private static func stop(group pid: pid_t, run: Run) {
        signal(group: pid, SIGTERM, run: run)
        if !waitForExit(pid, until: ContinuousClock.now.advanced(by: graceAfterTerm)) {
            signal(group: pid, SIGKILL, run: run)
            _ = waitForExit(pid, until: ContinuousClock.now.advanced(by: .seconds(5)))
        }
    }

    /// Whether the leader has exited by the deadline, without reaping it.
    private static func waitForExit(_ pid: pid_t, until deadline: ContinuousClock.Instant) -> Bool {
        while true {
            if let info = exitInfo(pid) { return info.si_pid != 0 }
            if ContinuousClock.now >= deadline { return false }
            usleep(20_000)
        }
    }

    /// The leader's state without reaping it, or nil when it hasn't exited. A signal that interrupts the wait is
    /// no answer, so it is asked again.
    private static func exitInfo(_ pid: pid_t) -> siginfo_t? {
        while true {
            var info = siginfo_t()
            if waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0 { return info.si_pid != 0 ? info : nil }
            if errno != EINTR { return nil }
        }
    }

    /// Whether the exited, unreaped leader left with status 0.
    private static func exitedCleanly(_ pid: pid_t) -> Bool {
        guard let info = exitInfo(pid) else { return false }
        return info.si_code == CLD_EXITED && info.si_status == 0
    }

    /// A pipe whose ends are close-on-exec and above the standard descriptors, so no other program started by
    /// this process inherits one and the spawn's descriptor moves can't be confused with them.
    private static func makePipe() -> (read: Int32, write: Int32)? {
        var ends: [Int32] = [0, 0]
        guard pipe(&ends) == 0 else { return nil }
        for index in 0 ..< 2 {
            let moved = fcntl(ends[index], F_DUPFD_CLOEXEC, 3)
            close(ends[index])
            guard moved >= 0 else {
                // The other end is still open whichever one failed.
                close(ends[1 - index])
                return nil
            }
            ends[index] = moved
        }
        return (ends[0], ends[1])
    }

    /// Starts the program in a new process group with no input and no error output, its output going
    /// to `standardOutput`, only the three standard descriptors passed on, every signal at its default
    /// and none blocked (the module ignores SIGTERM, and a child would otherwise inherit that).
    private static func spawn(_ arguments: [String], standardOutput: Int32) -> pid_t? {
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, standardOutput, STDOUT_FILENO)
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        // With the descriptor above the standard three (makePipe) this is never the program's own stdout.
        if standardOutput != STDOUT_FILENO { posix_spawn_file_actions_addclose(&actions, standardOutput) }
        var defaults = sigset_t()
        sigfillset(&defaults)
        var mask = sigset_t()
        sigemptyset(&mask)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setsigmask(&attributes, &mask)
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
            | POSIX_SPAWN_START_SUSPENDED
        posix_spawnattr_setflags(&attributes, Int16(flags))
        posix_spawnattr_setpgroup(&attributes, 0)
        let environment = ["PATH=/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin:/opt/homebrew/bin", "HOME=\(NSHomeDirectory())"]
        let argv = arguments.map { strdup($0) } + [nil]
        let envp = environment.map { strdup($0) } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid: pid_t = 0
        return posix_spawn(&pid, arguments[0], &actions, &attributes, argv, envp) == 0 ? pid : nil
    }

    /// Reads until the program closes its output, the limit plus one byte, the deadline or a cancel. `reachedEnd` is
    /// whether the program closed its output, which is the only way the whole of it was read.
    private static func readOutput(
        from descriptor: Int32,
        until deadline: ContinuousClock.Instant,
        limit: Int,
        run: Run
    ) -> (Data, overflowed: Bool, reachedEnd: Bool) {
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while !run.isCancelled {
            let remaining = ContinuousClock.now.duration(to: deadline)
            if remaining <= .zero { return (output, false, false) }
            var poller = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let wait = Int32(min(remaining.components.seconds * 1000 + remaining.components.attoseconds / 1_000_000_000_000_000, 200))
            let ready = poll(&poller, 1, max(wait, 1))
            if ready < 0 { if errno == EINTR { continue } else { return (output, false, false) } }
            guard ready > 0 else { continue }
            let count = read(descriptor, &buffer, min(buffer.count, limit + 1 - output.count))
            if count < 0 { if errno == EINTR { continue } else { return (output, false, false) } }
            if count == 0 { return (output, false, true) }
            output.append(contentsOf: buffer[0 ..< count])
            if output.count > limit { return (output, true, false) }
        }
        return (output, false, false)
    }
}
