//
//  ScriptRunnerTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation
import Testing
@testable import TriggersCore

/// These run real scripts, so they check what no stub can: descriptors, process groups and limits.
@Suite("Script runner")
struct ScriptRunnerTests {
    private func withScripts(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ScriptRunnerTests.\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder)
    }

    @discardableResult
    private func script(_ name: String, _ body: String, in folder: URL, executable: Bool = true, shebang: Bool = true) throws -> ScriptCondition {
        let url = folder.appending(path: name)
        try ((shebang ? "#!/bin/sh\n" : "") + body).write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: executable ? 0o755 : 0o644], ofItemAtPath: url.path)
        var condition = ScriptCondition()
        condition.chooseFile(url)
        return condition
    }

    @Test("A restored condition cannot run, share the approved reading or approve a replacement")
    func restoredScript() async throws {
        try await withScripts { folder in
            let selected = try script("selected.sh", "echo yes\n", in: folder)
            try #require(selected.hasCurrentSelection)
            let restored = try JSONDecoder().decode(ScriptCondition.self, from: JSONEncoder().encode(selected))
            #expect(restored.path == selected.path)
            #expect(!restored.hasCurrentSelection)
            #expect(restored.readingKey != selected.readingKey)
            #expect(await ScriptRunner.run(restored) == .failed)
            let replacement = try script("selected.sh", "echo yes\n", in: folder)
            #expect(!selected.hasCurrentSelection)
            #expect(replacement.readingKey != selected.readingKey)
            #expect(await ScriptRunner.run(selected) == .failed)
            #expect(await ScriptRunner.run(replacement) == .yes)
        }
    }

    @Test("Read-only AppleScript files can be selected, but direct scripts need execute permission")
    func selectionRequiresExecutable() async throws {
        try await withScripts { folder in
            let direct = try script("direct.sh", "echo yes", in: folder, executable: false)
            let apple = try script("example.applescript", "return 1", in: folder, executable: false, shebang: false)
            #expect(!direct.hasCurrentSelection)
            #expect(apple.hasCurrentSelection)
        }
    }

    private func result(
        _ name: String, _ body: String, in folder: URL, executable: Bool = true, shebang: Bool = true
    ) async throws -> ScriptReading {
        await ScriptRunner.run(try script(name, body, in: folder, executable: executable, shebang: shebang))
    }

    private func isAlive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0
    }

    @Test("A script's first line decides, and a nonzero exit is a failure")
    func answers() async throws {
        try await withScripts { folder in
            let r1 = try await result("yes.sh", "echo yes\n", in: folder)
            #expect(r1 == .yes)
            let r2 = try await result("no.sh", "echo 0\n", in: folder)
            #expect(r2 == .no)
            let r3 = try await result("bad.sh", "echo yes\nexit 3\n", in: folder)
            #expect(r3 == .failed)
        }
    }

    @Test("A script that can't start fails: not executable, no interpreter line, or gone")
    func cannotStart() async throws {
        try await withScripts { folder in
            let r4 = try await result("plain.sh", "echo yes\n", in: folder, executable: false)
            #expect(r4 == .failed)
            let r5 = try await result("bare.sh", "echo yes\n", in: folder, shebang: false)
            #expect(r5 == .failed)
            let gone = try script("gone.sh", "echo yes\n", in: folder)
            try FileManager.default.removeItem(atPath: gone.path)
            #expect(await ScriptRunner.run(gone) == .failed)
        }
    }

    @Test("Slow scripts don't hold up quick ones started at the same moment")
    func descriptorsAreNotShared() async throws {
        try await withScripts { folder in
            let slow = try script("slow.sh", "sleep 3\necho yes\n", in: folder)
            let quick = try script("quick.sh", "echo yes\n", in: folder)
            // Many pairs at once, so a pipe created for one is open while another script starts.
            let slowest = await withTaskGroup(of: TimeInterval.self) { group in
                for _ in 0 ..< 12 {
                    group.addTask { _ = await ScriptRunner.run(slow); return 0 }
                    group.addTask {
                        let started = Date.now
                        let reading = await ScriptRunner.run(quick)
                        return reading == .yes ? Date.now.timeIntervalSince(started) : 99
                    }
                }
                return await group.reduce(0, max)
            }
            #expect(slowest < 2, "A quick script waited for a slow one's pipe to close, or failed")
        }
    }

    @Test("A script past its timeout fails, and what it started is stopped with it")
    func timeoutStopsTheGroup() async throws {
        try await withScripts { folder in
            let marker = folder.appending(path: "child.pid")
            var hung = try script("hung.sh", "sleep 60 &\necho $! > '\(marker.path)'\nwait\n", in: folder)
            hung.timeoutSeconds = 1
            let started = Date.now
            #expect(await ScriptRunner.run(hung) == .failed)
            #expect(Date.now.timeIntervalSince(started) < 4)
            let pid = try pid_t(#require(Int32(String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))))
            try await Task.sleep(for: .milliseconds(500))
            #expect(!isAlive(pid), "The background sleep outlived its script")
        }
    }

    @Test("Cancelling a trigger stops its running script and child before the timeout")
    func cancellationStopsTheGroup() async throws {
        try await withScripts { folder in
            let marker = folder.appending(path: "child.pid")
            var condition = try script("cancel.sh", "sleep 60 &\necho $! > '\(marker.path)'\nwait\n", in: folder)
            condition.timeoutSeconds = 10
            let running = Task { [condition] in await ScriptRunner.run(condition) }
            defer { running.cancel() }
            let deadline = ContinuousClock.now + .seconds(4)
            var recordedPID: pid_t?
            while recordedPID == nil, ContinuousClock.now < deadline {
                if let text = try? String(contentsOf: marker, encoding: .utf8) {
                    recordedPID = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                if recordedPID == nil { try await Task.sleep(for: .milliseconds(20)) }
            }
            let pid = try #require(recordedPID)
            let cancelledAt = ContinuousClock.now
            running.cancel()
            #expect(await running.value == .failed)
            #expect(ContinuousClock.now - cancelledAt < .seconds(4))
            while isAlive(pid), ContinuousClock.now - cancelledAt < .seconds(4) {
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(!isAlive(pid))
        }
    }

    @Test("Something a script left running is stopped when the script ends")
    func leftoversAreStopped() async throws {
        try await withScripts { folder in
            let marker = folder.appending(path: "child.pid")
            let leaver = try script("leaver.sh", "sleep 60 >/dev/null 2>&1 &\necho $! > '\(marker.path)'\necho yes\n", in: folder)
            #expect(await ScriptRunner.run(leaver) == .yes)
            let pid = try pid_t(#require(Int32(String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))))
            try await Task.sleep(for: .milliseconds(500))
            #expect(!isAlive(pid))
        }
    }

    @Test("Output past 64 KiB is a failure, and is not read without end")
    func outputLimit() async throws {
        try await withScripts { folder in
            let flood = try script("flood.sh", "yes | head -c 5000000\n", in: folder)
            let started = Date.now
            #expect(await ScriptRunner.run(flood) == .failed)
            #expect(Date.now.timeIntervalSince(started) < 4)
            let r6 = try await result("big.sh", "head -c 60000 /dev/zero | tr '\\0' 'a'\n", in: folder)
            #expect(r6 == .no)
        }
    }

    @Test("The output limit is exact: 64 KiB is read whole, one byte more fails, even after a yes (TRG-014)")
    func outputLimitIsExact() async throws {
        try await withScripts { folder in
            let limit = ScriptCondition.outputLimit
            let exact = try await result("exact.sh", "head -c \(limit) /dev/zero | tr '\\0' 'a'\n", in: folder)
            #expect(exact == .no)
            let over = try await result("over.sh", "head -c \(limit + 1) /dev/zero | tr '\\0' 'a'\n", in: folder)
            #expect(over == .failed)
            let yesAtLimit = try await result("yes-limit.sh", "printf 'yes\\n'\nhead -c \(limit - 4) /dev/zero | tr '\\0' 'a'\n", in: folder)
            #expect(yesAtLimit == .yes)
            let yesOver = try await result("yes-over.sh", "printf 'yes\\n'\nhead -c \(limit - 3) /dev/zero | tr '\\0' 'a'\n", in: folder)
            #expect(yesOver == .failed, "A first line of yes doesn't excuse output past the limit")
        }
    }

    @Test("A yes printed before the timeout doesn't save a script that then hangs (TRG-014)")
    func yesThenHang() async throws {
        try await withScripts { folder in
            var hung = try script("yes-hang.sh", "echo yes\nsleep 60\n", in: folder)
            hung.timeoutSeconds = 1
            let started = Date.now
            #expect(await ScriptRunner.run(hung) == .failed)
            #expect(Date.now.timeIntervalSince(started) < 8)
        }
    }

    @Test("The timeout is the one set, between 1 and 10 s: a lower one is raised, a script past it fails (TRG-014)")
    func timeoutIsTheOneSet() async throws {
        #expect(ScriptCondition(timeoutSeconds: 0.05).clampedTimeout == 1)
        #expect(ScriptCondition(timeoutSeconds: 3).clampedTimeout == 3)
        #expect(ScriptCondition(timeoutSeconds: 3600).clampedTimeout == 10)
        try await withScripts { folder in
            var raised = try script("raised.sh", "sleep 0.1\necho yes\n", in: folder)
            raised.timeoutSeconds = 0.05
            #expect(await ScriptRunner.run(raised) == .yes, "0.05 s counts as the 1 s minimum")
            var slow = try script("slow-answer.sh", "sleep 2.5\necho yes\n", in: folder)
            slow.timeoutSeconds = 1
            #expect(await ScriptRunner.run(slow) == .failed, "Past 1 s it is stopped")
            slow.timeoutSeconds = 6
            #expect(await ScriptRunner.run(slow) == .yes, "Within 6 s it answers")
        }
    }

    @Test("A command's output is returned; a failing, hanging or missing command gives nil")
    func commandOutput() async {
        #expect(await ScriptRunner.output(of: ["/bin/echo", "Running = 1;"], timeout: 5) == "Running = 1;\n")
        #expect(await ScriptRunner.output(of: ["/usr/bin/false"], timeout: 5) == nil)
        #expect(await ScriptRunner.output(of: ["/nonexistent/tool"], timeout: 5) == nil)
        let started = Date.now
        #expect(await ScriptRunner.output(of: ["/bin/sleep", "30"], timeout: 1) == nil)
        #expect(Date.now.timeIntervalSince(started) < 5, "It is stopped at the timeout, not waited for")
    }
}
