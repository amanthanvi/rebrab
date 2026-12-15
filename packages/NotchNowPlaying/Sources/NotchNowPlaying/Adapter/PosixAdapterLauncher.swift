//
//  PosixAdapterLauncher.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Darwin
import Synchronization

/// Starts adapter children with `posix_spawn` (ADR 0016 §4, after ADR 0008).
///
/// Each child gets its own process group, a stdin pipe only Rebrab holds, pipes for its
/// output, no other descriptor, and default signal handling. Its output is read on a
/// private queue and it is reaped on its own thread. Every child still alive is stopped
/// before the app exits: on `NSApplication.willTerminateNotification`, and on any other
/// exit path through `stopAllSynchronously()`, which the notch suite's termination hook
/// calls (a restart ends in `exit(0)` without posting the notification).
public struct PosixAdapterLauncher: AdapterLaunching {
    public var timing: AdapterStopTiming
    /// A longer output line is dropped. Artwork arrives inline as base64.
    public var maxLineBytes: Int

    public init(timing: AdapterStopTiming = .standard, maxLineBytes: Int = 16 << 20) {
        self.timing = timing
        self.maxLineBytes = maxLineBytes
    }

    public func launch(_ command: AdapterCommand, events: AdapterChildEvents) throws -> any AdapterChild {
        Self.installQuitHook()
        return try SpawnedAdapterChild.spawn(command, timing: timing, maxLineBytes: maxLineBytes, events: events)
    }

    /// The children not yet reaped.
    public static var liveProcessIdentifiers: [pid_t] {
        SpawnedAdapterChild.live.withLock { Array($0.keys) }
    }

    /// Stops every child not yet reaped and waits for each, at most the grace period, the
    /// kill delay and 1 s more. Runs before the app exits.
    public static func stopAllSynchronously() {
        let children = SpawnedAdapterChild.live.withLock { Array($0.values) }
        for child in children {
            child.closeInput()
        }
        for child in children {
            child.finishSynchronously()
        }
    }

    private static let quitHookInstalled = Mutex(false)

    private static func installQuitHook() {
        let first = quitHookInstalled.withLock { installed in
            defer { installed = true }
            return !installed
        }
        guard first else { return }
        // Module stop starts each child's stop on a timer that won't run once the app exits.
        // This finishes it, whichever termination observer runs first.
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: nil
        ) { _ in
            stopAllSynchronously()
        }
    }
}

final class SpawnedAdapterChild: AdapterChild {
    private struct State {
        var input: Int32
        var exited = false
        var stopping = false
        /// The pending SIGTERM and SIGKILL, cancelled once the child is reaped.
        var timers: [PendingSignal] = []
    }

    /// A scheduled signal. `DispatchWorkItem.cancel()` is safe from any thread.
    private struct PendingSignal: @unchecked Sendable {
        let item: DispatchWorkItem
    }

    /// Every child not yet reaped, by process ID.
    static let live = Mutex<[pid_t: SpawnedAdapterChild]>([:])

    let pid: pid_t
    private let timing: AdapterStopTiming
    private let queue: DispatchQueue
    private let state: Mutex<State>
    private let reaped = DispatchGroup()
    /// Left by each pipe's reader once it has read to the end.
    private let drained = DispatchGroup()

    private init(pid: pid_t, input: Int32, timing: AdapterStopTiming) {
        self.pid = pid
        self.timing = timing
        queue = DispatchQueue(label: "com.amanthanvi.rebrab.mediaremote-adapter.\(pid)")
        state = Mutex(State(input: input))
        reaped.enter()
    }

    static func spawn(
        _ command: AdapterCommand,
        timing: AdapterStopTiming,
        maxLineBytes: Int,
        events: AdapterChildEvents
    ) throws -> SpawnedAdapterChild {
        var opened: [Int32] = []
        func makePipe() throws -> (read: Int32, write: Int32) {
            var fds: [Int32] = [-1, -1]
            guard pipe(&fds) == 0 else { throw AdapterLaunchError(code: errno) }
            opened += fds
            // Close-on-exec, so no other child Rebrab starts holds the adapter's stdin open.
            for fd in fds {
                _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            }
            return (fds[0], fds[1])
        }
        let pid: pid_t
        let input, output, errors: (read: Int32, write: Int32)
        do {
            input = try makePipe()
            output = try makePipe()
            errors = try makePipe()
            pid = try posixSpawn(command, stdin: input.read, stdout: output.write, stderr: errors.write)
        } catch {
            for fd in opened {
                close(fd)
            }
            throw error
        }
        close(input.read)
        close(output.write)
        close(errors.write)

        let child = SpawnedAdapterChild(pid: pid, input: input.write, timing: timing)
        live.withLock { $0[pid] = child }
        let drained = child.drained
        drained.enter()
        LineReader.start(
            fd: output.read,
            queue: child.queue,
            policy: LineReader.Policy(limit: maxLineBytes, truncates: false, deliversTail: false),
            deliver: events.line,
            dropped: events.droppedLine,
            finished: { drained.leave() }
        )
        drained.enter()
        LineReader.start(
            fd: errors.read,
            queue: child.queue,
            policy: LineReader.Policy(limit: 1024, truncates: true, deliversTail: true),
            deliver: { data in events.diagnostic(String(bytes: data, encoding: .utf8) ?? "\(data.count) bytes, not UTF-8") },
            dropped: {},
            finished: { drained.leave() }
        )
        child.startReaper(onExit: events.exit)
        return child
    }

    private static func posixSpawn(_ command: AdapterCommand, stdin: Int32, stdout: Int32, stderr: Int32) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, stdin, STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&actions, stdout, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, stderr, STDERR_FILENO)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Its own group, so a stop reaches anything it starts. Only the three pipes are
        // inherited, and every signal starts at its default action, unblocked.
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        posix_spawnattr_setflags(&attributes, Int16(flags))
        posix_spawnattr_setpgroup(&attributes, 0)
        var everySignal = sigset_t(UInt32.max)
        posix_spawnattr_setsigdefault(&attributes, &everySignal)
        var noSignal = sigset_t(0)
        posix_spawnattr_setsigmask(&attributes, &noSignal)

        let argv = ([command.executable] + command.arguments).map { strdup($0) } + [nil]
        let envp = command.environment.sorted { $0.key < $1.key }.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            for pointer in argv + envp {
                free(pointer)
            }
        }
        var pid: pid_t = 0
        let result = posix_spawn(&pid, command.executable, &actions, &attributes, argv, envp)
        guard result == 0 else { throw AdapterLaunchError(code: result) }
        return pid
    }

    // MARK: Stopping

    func stop() {
        closeInput()
        let terminate = DispatchWorkItem { [weak self] in self?.terminate() }
        let scheduled = state.withLock { state in
            defer { state.stopping = true }
            guard !state.stopping, !state.exited else { return false }
            state.timers.append(PendingSignal(item: terminate))
            return true
        }
        if scheduled {
            queue.asyncAfter(deadline: .now() + timing.grace.dispatchInterval, execute: terminate)
        }
    }

    /// SIGTERM now and SIGKILL after the kill delay, unless the child has been reaped.
    private func terminate() {
        let kill = DispatchWorkItem { [weak self] in self?.signalGroup(SIGKILL) }
        let sent = state.withLock { state in
            guard !state.exited else { return false }
            _ = killpg(pid, SIGTERM)
            state.timers.append(PendingSignal(item: kill))
            return true
        }
        if sent {
            queue.asyncAfter(deadline: .now() + timing.killAfter.dispatchInterval, execute: kill)
        }
    }

    func closeInput() {
        state.withLock { state in
            if state.input >= 0 {
                close(state.input)
                state.input = -1
            }
        }
    }

    /// Escalates from a closed stdin to SIGKILL, waiting at each step until it's reaped.
    func finishSynchronously() {
        closeInput()
        if reaped.wait(timeout: .now() + timing.grace.dispatchInterval) == .success { return }
        signalGroup(SIGTERM)
        if reaped.wait(timeout: .now() + timing.killAfter.dispatchInterval) == .success { return }
        signalGroup(SIGKILL)
        _ = reaped.wait(timeout: .now() + .seconds(1))
    }

    /// Signals the child's group, but only before the child is reaped, so the group ID
    /// can't belong to anyone else yet.
    private func signalGroup(_ signal: Int32) {
        state.withLock { state in
            guard !state.exited else { return }
            _ = killpg(pid, signal)
        }
    }

    // MARK: Reaping

    private func startReaper(onExit: @escaping @Sendable (AdapterExit) -> Void) {
        let thread = Thread { [self] in
            // Wait without reaping, so the group ID stays reserved while anything the child
            // left in its group is killed.
            var info = siginfo_t()
            var waited: Int32
            repeat {
                waited = waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT)
            } while waited == -1 && errno == EINTR
            let stillOurs = waited == 0
            let timers = state.withLock { state in
                state.exited = true
                if stillOurs {
                    _ = killpg(pid, SIGKILL)
                }
                defer { state.timers = [] }
                return state.timers
            }
            for timer in timers {
                timer.item.cancel()
            }
            // Dropped while the zombie still holds the pid, so no newer child can share it.
            Self.live.withLock { live in
                if live[pid] === self {
                    live[pid] = nil
                }
            }
            var status: Int32 = 0
            var reapedHere: pid_t = -1
            if stillOurs {
                repeat {
                    reapedHere = waitpid(pid, &status, 0)
                } while reapedHere == -1 && errno == EINTR
            }
            closeInput()
            reaped.leave()
            // Lines first: the exit follows on the readers' queue once both pipes have
            // ended, or after 1 s if something outside the group still holds one.
            _ = drained.wait(timeout: .now() + .seconds(1))
            let exit = Self.exit(reaped: reapedHere == pid, status: status)
            queue.async {
                onExit(exit)
            }
        }
        thread.name = "MediaRemote adapter reaper"
        thread.start()
    }

    /// How the child ended: decoded from `waitpid`'s status if this thread reaped it, and
    /// unknown otherwise, since then no status was read.
    static func exit(reaped: Bool, status: Int32) -> AdapterExit {
        guard reaped else { return .unknown }
        let signal = status & 0x7F
        return signal == 0 ? .exited((status >> 8) & 0xFF) : .signaled(signal)
    }
}

extension Duration {
    var dispatchInterval: DispatchTimeInterval {
        let (seconds, attoseconds) = components
        return .nanoseconds(Int(seconds) * 1_000_000_000 + Int(attoseconds / 1_000_000_000))
    }
}
