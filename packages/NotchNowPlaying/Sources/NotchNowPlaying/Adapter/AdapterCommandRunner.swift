//
//  AdapterCommandRunner.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Synchronization

/// Runs one-shot adapter functions, such as `send 2` or `seek <micros>`, against the same
/// framework the stream uses (ADR 0016 §4).
///
/// Each run is its own child: the same prologue, script and clean environment, checked by
/// the same code check before it starts, and ended if it hasn't exited after the timeout.
public struct AdapterCommandRunner: Sendable {
    private let framework: URL
    private let codeCheck: AdapterCodeCheck
    private let launcher: any AdapterLaunching
    private let timeout: Duration
    /// Told why the code check refused a run: the check's reason only, never the command.
    public var onRefused: @Sendable (String) -> Void = { _ in }

    public init?(
        stream: AdapterCommand,
        codeCheck: AdapterCodeCheck,
        launcher: any AdapterLaunching = PosixAdapterLauncher(),
        timeout: Duration = .seconds(3)
    ) {
        guard let framework = stream.framework else { return nil }
        self.framework = framework
        self.codeCheck = codeCheck
        self.launcher = launcher
        self.timeout = timeout
    }

    /// The command for `arguments`, such as `["send", "2"]`.
    public func command(_ arguments: [String]) -> AdapterCommand {
        AdapterCommand(
            executable: AdapterCodeCheck.interpreter,
            arguments: AdapterCommand.leadingArguments(framework: framework) + arguments,
            environment: AdapterCommand.cleanEnvironment(),
            framework: framework
        )
    }

    /// Runs `arguments` and returns how the child ended, or nil when the code check refused
    /// it, it couldn't start, or it didn't end within the timeout (it is stopped then).
    public func run(_ arguments: [String]) async -> AdapterExit? {
        // A caller already cancelled, as by Now Playing stopping, starts nothing.
        guard !Task.isCancelled else { return nil }
        let command = command(arguments)
        do {
            try codeCheck(command)
        } catch let error as AdapterCodeCheckError {
            onRefused(error.reason)
            return nil
        } catch {
            onRefused("the check failed")
            return nil
        }
        let ended = OneShotExit()
        let child: any AdapterChild
        do {
            child = try launcher.launch(
                command,
                events: AdapterChildEvents(line: { _ in }, diagnostic: { _ in }, exit: { ended.finish($0) })
            )
        } catch {
            return nil
        }
        let exit = await ended.wait(timeout: timeout)
        if exit == nil {
            child.stop()
        }
        return exit
    }
}

/// The exit of one child, awaited with a deadline.
private final class OneShotExit: Sendable {
    private struct State {
        var exit: AdapterExit?
        var waiter: CheckedContinuation<AdapterExit?, Never>?
        /// The deadline passed, so a waiter that arrives late returns at once.
        var timedOut = false
    }

    private let state = Mutex(State())

    func finish(_ exit: AdapterExit) {
        let waiter = state.withLock { state -> CheckedContinuation<AdapterExit?, Never>? in
            state.exit = exit
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume(returning: exit)
    }

    func wait(timeout: Duration) async -> AdapterExit? {
        await withTaskGroup(of: AdapterExit?.self) { group in
            group.addTask {
                await withCheckedContinuation { continuation in
                    let answer = self.state.withLock { state -> AdapterExit?? in
                        if let exit = state.exit { return .some(exit) }
                        if state.timedOut { return .some(nil) }
                        state.waiter = continuation
                        return nil
                    }
                    if let answer {
                        continuation.resume(returning: answer)
                    }
                }
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            if first == nil {
                // The deadline passed: release the waiter, or tell a late one, so the group
                // can finish.
                let waiter = state.withLock { state -> CheckedContinuation<AdapterExit?, Never>? in
                    state.timedOut = true
                    defer { state.waiter = nil }
                    return state.waiter
                }
                waiter?.resume(returning: nil)
            }
            group.cancelAll()
            return first
        }
    }
}
