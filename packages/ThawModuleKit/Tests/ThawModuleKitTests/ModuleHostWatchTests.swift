//
//  ModuleHostWatchTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import ThawModuleKit

/// A module ends when the Rebrab that launched it ends, however it ends.
@MainActor
@Suite("A module ends with its host", .serialized)
struct ModuleHostWatchTests {
    @MainActor
    private final class Exits {
        var count = 0
    }

    /// Waits up to seconds for the exit, letting the main queue run.
    private func waitForExit(_ exits: Exits, seconds: Double = 5) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
        while exits.count == 0, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func start(_ path: String, _ arguments: [String] = []) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        try process.run()
        return process
    }

    private func host(_ pid: String) -> [String: String] {
        ["THAW_HOST_PID": pid]
    }

    @Test("The host's process ID is read from THAW_HOST_PID, and nothing else counts as one")
    func hostProcessVariable() {
        #expect(ModuleHostWatch.hostProcess(environment: [:]) == .absent)
        #expect(ModuleHostWatch.hostProcess(environment: ["THAW_HOST_BUNDLE_ID": "com.example"]) == .absent)
        #expect(ModuleHostWatch.hostProcess(environment: host("4242")) == .identifier(4242))
        #expect(ModuleHostWatch.hostProcess(environment: host("")) == .malformed)
        #expect(ModuleHostWatch.hostProcess(environment: host("rebrab")) == .malformed)
        #expect(ModuleHostWatch.hostProcess(environment: host("0")) == .malformed)
        #expect(ModuleHostWatch.hostProcess(environment: host("-5")) == .malformed)
    }

    @Test("With no host named, or a malformed one, the module runs on its own and nothing is watched")
    func noHostNoWatch() {
        let exits = Exits()
        for environment in [[:], host("x")] {
            let watch = ModuleHostWatch.endWithHost(environment: environment, hostBundleIdentifier: nil, isHost: { _, _ in true }) { exits.count += 1 }
            #expect(watch == nil)
        }
        #expect(exits.count == 0)
    }

    @Test("A host that has ended by the time the module starts ends it at once")
    func hostAlreadyGone() throws {
        let finished = try start("/usr/bin/true")
        finished.waitUntilExit()
        let exits = Exits()
        let watch = ModuleHostWatch.endWithHost(
            environment: host(String(finished.processIdentifier)), hostBundleIdentifier: nil
        ) { exits.count += 1 }
        #expect(watch == nil)
        #expect(exits.count == 1)
    }

    @Test("A process ID now used by another app doesn't count as the host")
    func reusedIdentifierIsNotTheHost() {
        let exits = Exits()
        let watch = ModuleHostWatch.endWithHost(
            environment: host(String(getpid())), hostBundleIdentifier: "com.example.not-this-process"
        ) { exits.count += 1 }
        #expect(watch == nil)
        #expect(exits.count == 1)
    }

    @Test("A running host is watched, and its end, by a signal, ends the module once")
    func hostEndsLater() async throws {
        let host = try start("/bin/sleep", ["30"])
        defer { if host.isRunning { host.terminate() } }
        let exits = Exits()
        let watch = ModuleHostWatch.endWithHost(
            environment: self.host(String(host.processIdentifier)), hostBundleIdentifier: nil
        ) { exits.count += 1 }
        #expect(watch != nil)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(exits.count == 0, "Nothing happens while the host runs")
        kill(host.processIdentifier, SIGTERM)
        await waitForExit(exits)
        #expect(exits.count == 1)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(exits.count == 1, "It ends the module once")
        _ = watch
    }

    @Test("Cancelling the watch ends nothing")
    func cancelledWatch() async throws {
        let host = try start("/bin/sleep", ["30"])
        let exits = Exits()
        let watch = ModuleHostWatch(pid: host.processIdentifier) { exits.count += 1 }
        watch.cancel()
        host.terminate()
        host.waitUntilExit()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(exits.count == 0)
    }
}
