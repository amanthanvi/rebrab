//
//  PosixAdapterLauncherTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Darwin
import Foundation
import NotchNowPlaying
import Synchronization
import Testing

/// Real children, run one at a time because `stopAllSynchronously` reaches every child.
@Suite("PosixAdapterLauncher", .serialized)
struct PosixAdapterLauncherTests {
    /// SIGTERM can't be what ended a child stopped under this timing within the test's wait.
    private static let eofOnly = AdapterStopTiming(grace: .seconds(30), killAfter: .seconds(30))
    private static let quick = AdapterStopTiming(grace: .milliseconds(100), killAfter: .milliseconds(200))

    private static let ignoresSIGTERM = AdapterCommand(
        executable: "/usr/bin/perl",
        arguments: ["-e", #"$SIG{TERM} = "IGNORE"; $| = 1; print "up\n"; select(undef, undef, undef, 60)"#],
        environment: ["PATH": "/usr/bin:/bin"]
    )

    private func shell(_ script: String) -> AdapterCommand {
        AdapterCommand(executable: "/bin/sh", arguments: ["-c", script], environment: ["PATH": "/usr/bin:/bin"])
    }

    @Test func closingStdinEndsAChildThatWaitsForEOF() async throws {
        let recorder = ChildRecorder()
        let child = try PosixAdapterLauncher(timing: Self.eofOnly).launch(
            shell("printf 'one\\ntwo\\n'; printf three; exec cat > /dev/null"),
            events: recorder.events
        )
        #expect(getpgid(child.pid) == child.pid)
        #expect(PosixAdapterLauncher.liveProcessIdentifiers.contains(child.pid))
        try await recorder.waitForLines(2)

        child.stop()

        #expect(try await recorder.waitForExit(within: .seconds(5)) == .exited(0))
        // "three" has no newline, so it is never delivered as a line.
        #expect(recorder.lines == ["one", "two"])
        #expect(groupIsGone(child.pid))
        #expect(!PosixAdapterLauncher.liveProcessIdentifiers.contains(child.pid))
    }

    @Test func aChildIgnoringEOFGetsSIGTERM() async throws {
        let recorder = ChildRecorder()
        let timing = AdapterStopTiming(grace: .milliseconds(100), killAfter: .seconds(30))
        let child = try PosixAdapterLauncher(timing: timing).launch(
            shell("echo up; while :; do sleep 0.05; done"),
            events: recorder.events
        )
        try await recorder.waitForLines(1)

        child.stop()

        #expect(try await recorder.waitForExit(within: .seconds(5)) == .signaled(SIGTERM))
        #expect(groupIsGone(child.pid))
    }

    @Test func aChildIgnoringSIGTERMGetsSIGKILLAndSoDoesItsGroup() async throws {
        let recorder = ChildRecorder()
        let child = try PosixAdapterLauncher(timing: Self.quick).launch(
            shell("trap '' TERM; sleep 30 & echo $!; while :; do sleep 0.05; done"),
            events: recorder.events
        )
        try await recorder.waitForLines(1)
        let grandchild = try #require(pid_t(recorder.lines[0]))

        child.stop()
        child.stop()

        #expect(try await recorder.waitForExit(within: .seconds(5)) == .signaled(SIGKILL))
        #expect(groupIsGone(child.pid))
        #expect(await processEnds(grandchild))
    }

    @Test func aLeaderThatEndsTakesItsGroupWithIt() async throws {
        let recorder = ChildRecorder()
        let child = try PosixAdapterLauncher(timing: Self.eofOnly).launch(
            shell("trap '' TERM; sleep 30 & echo $!; exit 3"),
            events: recorder.events
        )

        #expect(try await recorder.waitForExit(within: .seconds(5)) == .exited(3))
        try await recorder.waitForLines(1)
        let grandchild = try #require(pid_t(recorder.lines[0]))
        #expect(await processEnds(grandchild))
        #expect(groupIsGone(child.pid))
    }

    @Test func stopAllSynchronouslyEndsEveryChildBeforeReturning() async throws {
        let recorder = ChildRecorder()
        // One process that ignores SIGTERM: a shell's sleep children could still be in the
        // group, as unreaped orphans, when the call returns.
        let child = try PosixAdapterLauncher(timing: Self.quick).launch(Self.ignoresSIGTERM, events: recorder.events)
        try await recorder.waitForLines(1)

        PosixAdapterLauncher.stopAllSynchronously()

        #expect(groupIsGone(child.pid))
        #expect(PosixAdapterLauncher.liveProcessIdentifiers.isEmpty)
        #expect(try await recorder.waitForExit(within: .seconds(1)) == .signaled(SIGKILL))
    }

    @Test func theChildInheritsOnlyItsPipesAndItsGivenEnvironment() async throws {
        let inheritable = open("/dev/null", O_RDONLY)
        defer { close(inheritable) }
        #expect(inheritable > 2)
        let recorder = ChildRecorder()
        let command = AdapterCommand(
            executable: "/bin/sh",
            arguments: ["-c", "for fd in 0 1 2 \(inheritable); do [ -e /dev/fd/$fd ] && echo open $fd; done; /usr/bin/env"],
            environment: ["ONLY": "this"]
        )
        _ = try PosixAdapterLauncher(timing: Self.eofOnly).launch(command, events: recorder.events)

        #expect(try await recorder.waitForExit(within: .seconds(5)) == .exited(0))
        let lines = recorder.lines
        #expect(lines.filter { $0.hasPrefix("open") } == ["open 0", "open 1", "open 2"])
        // sh adds PWD and SHLVL of its own; nothing comes from the test process.
        let names = Set(lines.filter { $0.contains("=") }.compactMap { $0.split(separator: "=").first.map(String.init) })
        #expect(names.isSubset(of: ["ONLY", "PWD", "SHLVL", "OLDPWD", "_"]))
        #expect(lines.contains("ONLY=this"))
    }

    @Test func aLineOverTheLimitIsDropped() async throws {
        let recorder = ChildRecorder()
        _ = try PosixAdapterLauncher(timing: Self.eofOnly, maxLineBytes: 8).launch(
            shell("printf '0123456789abcdef\\nok\\n12345678\\n'"),
            events: recorder.events
        )

        #expect(try await recorder.waitForExit(within: .seconds(5)) == .exited(0))
        #expect(recorder.lines == ["ok", "12345678"])
        #expect(recorder.dropped == 1)
    }

    @Test func aLongLineArrivesWholeAcrossManyReads() async throws {
        let recorder = ChildRecorder()
        _ = try PosixAdapterLauncher(timing: Self.eofOnly).launch(
            shell("head -c 300000 /dev/zero | tr '\\0' a; echo; echo after"),
            events: recorder.events
        )

        #expect(try await recorder.waitForExit(within: .seconds(5)) == .exited(0))
        let lines = recorder.lines
        #expect(lines.count == 2)
        #expect(lines.first?.utf8.count == 300_000)
        #expect(lines.first?.allSatisfy { $0 == "a" } == true)
        #expect(lines.last == "after")
        #expect(recorder.dropped == 0)
    }

    @Test func aLongLineOverTheLimitIsDroppedAndReported() async throws {
        let recorder = ChildRecorder()
        _ = try PosixAdapterLauncher(timing: Self.eofOnly, maxLineBytes: 100_000).launch(
            shell("echo before; head -c 200000 /dev/zero | tr '\\0' a; echo; echo after"),
            events: recorder.events
        )

        #expect(try await recorder.waitForExit(within: .seconds(5)) == .exited(0))
        #expect(recorder.lines == ["before", "after"])
        #expect(recorder.dropped == 1)
    }

    @Test func everyLineArrivesBeforeTheExit() async throws {
        let recorder = ChildRecorder()
        _ = try PosixAdapterLauncher(timing: Self.eofOnly).launch(
            shell("i=0; while [ $i -lt 2000 ]; do echo line $i; i=$((i + 1)); done; echo oops >&2; exit 4"),
            events: recorder.events
        )

        #expect(try await recorder.waitForExit(within: .seconds(10)) == .exited(4))
        #expect(recorder.linesAtExit == 2000)
        #expect(recorder.diagnosticsAtExit == ["oops"])
    }

    @Test func aLongErrorLineIsCutTo1KiB() async throws {
        let recorder = ChildRecorder()
        _ = try PosixAdapterLauncher(timing: Self.eofOnly).launch(
            shell("head -c 3000 /dev/zero | tr '\\0' e >&2; echo >&2; printf tail >&2"),
            events: recorder.events
        )

        #expect(try await recorder.waitForExit(within: .seconds(5)) == .exited(0))
        let diagnostics = recorder.diagnostics
        #expect(diagnostics.map(\.utf8.count) == [1024, 4])
        #expect(diagnostics.last == "tail")
    }

    @Test func willTerminateEndsEveryChildBeforeThePostReturns() async throws {
        let recorder = ChildRecorder()
        // One process that ignores SIGTERM: a shell's sleep children could still be in the
        // group, as unreaped orphans, when the call returns.
        let child = try PosixAdapterLauncher(timing: Self.quick).launch(Self.ignoresSIGTERM, events: recorder.events)
        try await recorder.waitForLines(1)

        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: nil)

        #expect(groupIsGone(child.pid))
        #expect(PosixAdapterLauncher.liveProcessIdentifiers.isEmpty)
    }

    @Test func standardErrorArrivesAsDiagnostics() async throws {
        let recorder = ChildRecorder()
        _ = try PosixAdapterLauncher(timing: Self.eofOnly).launch(shell("echo broken >&2"), events: recorder.events)

        #expect(try await recorder.waitForExit(within: .seconds(5)) == .exited(0))
        try await recorder.waitFor { !$0.diagnostics.isEmpty }
        #expect(recorder.diagnostics == ["broken"])
    }

    // MARK: Perl's library path

    /// A scratch folder with a `strict.pm` that records that it ran, as a module planted in
    /// `/Library/Perl` would.
    private func plantedStrict() throws -> (folder: URL, marker: URL) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "adapter-inc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let marker = folder.appending(path: "ran")
        let module = "package strict; open(my $f, '>', '\(marker.path(percentEncoded: false))'); close $f; sub import {} sub unimport {} 1;\n"
        try Data(module.utf8).write(to: folder.appending(path: "strict.pm"))
        return (folder, marker)
    }

    /// `script` run as the adapter is, through its prologue and with its path-file switches,
    /// with `PERL5LIB` set for this child only.
    private func throughPrologue(_ script: URL, perl5lib: String) -> AdapterCommand {
        AdapterCommand(
            executable: "/usr/bin/perl",
            arguments: AdapterCommand.perlPrologue + [script.path(percentEncoded: false)],
            environment: ["PATH": "/usr/bin:/bin", "PERL5LIB": perl5lib].merging(AdapterCommand.perlEnvironment) { _, new in new }
        )
    }

    /// `PERL5LIB` entries that look like `/System/Library/Perl/` or climb out of it.
    private func hostileLibraryPath(to folder: URL) -> String {
        let path = folder.path(percentEncoded: false)
        return [
            "/System/Library/Perl/../../..\(path)",
            "/System/Library/Perl/5.34/../../../..\(path)",
            "/System/Library/Perl/./5.34",
            "/System/Library/Perl/5.34/",
            ".",
            path,
        ].joined(separator: ":")
    }

    /// Whether the prologue may keep an `@INC` entry.
    private static func isAllowed(_ entry: String) -> Bool {
        entry.wholeMatch(of: /\/System\/Library\/Perl\/(?:Extras\/)?\d+\.\d+(?:\/darwin-thread-multi-2level)?/) != nil
    }

    @Test func thePrologueKeepsOnlyTheAllowedSystemPerlEntriesInINC() async throws {
        let planted = try plantedStrict()
        defer { try? FileManager.default.removeItem(at: planted.folder) }
        let script = planted.folder.appending(path: "inc.pl")
        try Data("print \"$_\\n\" for @INC;\n".utf8).write(to: script)
        let recorder = ChildRecorder()

        _ = try PosixAdapterLauncher(timing: Self.eofOnly).launch(
            throughPrologue(script, perl5lib: hostileLibraryPath(to: planted.folder)),
            events: recorder.events
        )

        #expect(try await recorder.waitForExit(within: .seconds(5)) == .exited(0))
        let inc = recorder.lines
        #expect(!inc.isEmpty)
        for entry in inc {
            #expect(Self.isAllowed(entry), "\(entry) is off the allowlist")
            let parts = entry.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
            #expect(!parts.contains(".") && !parts.contains("..") && !parts.contains(""), "\(entry) has a . or .. or empty component")
        }
        // The core library itself, which holds every module the adapter's script loads.
        #expect(inc.contains { $0.hasSuffix("/darwin-thread-multi-2level") && !$0.contains("Extras") })
    }

    @Test func aPathThatClimbsOutOfSystemPerlDoesNotLoad() async throws {
        let planted = try plantedStrict()
        defer { try? FileManager.default.removeItem(at: planted.folder) }
        let script = planted.folder.appending(path: "uses-strict.pl")
        try Data("use strict; print \"ok\\n\";\n".utf8).write(to: script)
        let climbing = "/System/Library/Perl/../../..\(planted.folder.path(percentEncoded: false))"

        // Round 3's prefix test let this through, so the test can tell.
        let control = ChildRecorder()
        let prefixOnly = AdapterCommand(
            executable: "/usr/bin/perl",
            arguments: ["-e", #"BEGIN { @INC = grep { index($_, "/System/Library/Perl/") == 0 } @INC } do shift; die $@ if $@"#, "--", script.path(percentEncoded: false)],
            environment: ["PATH": "/usr/bin:/bin", "PERL5LIB": climbing]
        )
        _ = try PosixAdapterLauncher(timing: Self.eofOnly).launch(prefixOnly, events: control.events)
        #expect(try await control.waitForExit(within: .seconds(5)) == .exited(0))
        #expect(FileManager.default.fileExists(atPath: planted.marker.path(percentEncoded: false)))
        try FileManager.default.removeItem(at: planted.marker)

        let recorder = ChildRecorder()
        _ = try PosixAdapterLauncher(timing: Self.eofOnly).launch(throughPrologue(script, perl5lib: climbing), events: recorder.events)

        #expect(try await recorder.waitForExit(within: .seconds(5)) == .exited(0))
        #expect(recorder.lines == ["ok"])
        #expect(!FileManager.default.fileExists(atPath: planted.marker.path(percentEncoded: false)))
    }

    @Test func aScriptThePrologueCantReadExitsNonZeroAndSaysSo() async throws {
        let recorder = ChildRecorder()
        let missing = URL(fileURLWithPath: "/nonexistent/mediaremote-adapter.pl")

        _ = try PosixAdapterLauncher(timing: Self.eofOnly).launch(throughPrologue(missing, perl5lib: ""), events: recorder.events)

        let exit = try await recorder.waitForExit(within: .seconds(5))
        #expect(exit != .exited(0))
        #expect(recorder.diagnosticsAtExit == ["cannot read /nonexistent/mediaremote-adapter.pl"])
    }

    @Test func aModulePlantedOnPERL5LIBDoesNotLoadThroughThePrologue() async throws {
        let planted = try plantedStrict()
        defer { try? FileManager.default.removeItem(at: planted.folder) }
        let script = planted.folder.appending(path: "uses-strict.pl")
        try Data("use strict; print \"ok\\n\";\n".utf8).write(to: script)

        // Without the prologue the plant loads, so the test can tell.
        let control = ChildRecorder()
        let plain = AdapterCommand(
            executable: "/usr/bin/perl",
            arguments: [script.path(percentEncoded: false)],
            environment: ["PATH": "/usr/bin:/bin", "PERL5LIB": planted.folder.path(percentEncoded: false)]
        )
        _ = try PosixAdapterLauncher(timing: Self.eofOnly).launch(plain, events: control.events)
        #expect(try await control.waitForExit(within: .seconds(5)) == .exited(0))
        #expect(FileManager.default.fileExists(atPath: planted.marker.path(percentEncoded: false)))
        try FileManager.default.removeItem(at: planted.marker)

        let recorder = ChildRecorder()
        _ = try PosixAdapterLauncher(timing: Self.eofOnly).launch(throughPrologue(script, perl5lib: planted.folder.path(percentEncoded: false)), events: recorder.events)

        #expect(try await recorder.waitForExit(within: .seconds(5)) == .exited(0))
        #expect(recorder.lines == ["ok"])
        #expect(!FileManager.default.fileExists(atPath: planted.marker.path(percentEncoded: false)))
    }

    // MARK: The drain cap

    @Test func theExitArrivesAfterTheCapWhenADetachedGrandchildHoldsTheOutput() async throws {
        let recorder = ChildRecorder()
        // The grandchild starts its own session, so it leaves the child's group and keeps
        // stdout open for 10 s after the child exits, well past the 1 s cap. The child waits
        // until it has, or the group kill at the child's exit would take it too.
        let script = """
        use POSIX (); pipe(my $r, my $w); my $p = fork();
        if ($p == 0) { close $r; POSIX::setsid(); syswrite $w, "x"; close $w; sleep 10; exit 0 }
        close $w; sysread $r, my $b, 1; $| = 1; print "$p\\n"; exit 5
        """
        let command = AdapterCommand(executable: "/usr/bin/perl", arguments: ["-e", script], environment: ["PATH": "/usr/bin:/bin"])
        let started = ContinuousClock.now

        _ = try PosixAdapterLauncher(timing: Self.eofOnly).launch(command, events: recorder.events)
        try await recorder.waitForLines(1)
        let grandchild = try #require(pid_t(recorder.lines[0]))
        defer { kill(grandchild, SIGKILL) }

        #expect(try await recorder.waitForExit(within: .milliseconds(2500)) == .exited(5))
        #expect(ContinuousClock.now - started < .milliseconds(3000))
        #expect(kill(grandchild, 0) == 0, "the grandchild still holds the pipe")
    }

    // MARK: The real adapter

    /// A built `MediaRemoteAdapter.framework`, such as the one in a Rebrab build's
    /// `Contents/Frameworks`. These tests read Now Playing state and play nothing.
    private static let builtFramework = ProcessInfo.processInfo.environment["REBRAB_ADAPTER_FRAMEWORK"]
    /// Set where MediaRemote answers (a Mac with a login session, not CI), for the tests that
    /// wait for the stream's first line.
    private static let expectsStream = builtFramework != nil
        && ProcessInfo.processInfo.environment["REBRAB_ADAPTER_EXPECT_STREAM"] == "1"

    @Test(.enabled(if: builtFramework != nil, "REBRAB_ADAPTER_FRAMEWORK names no built adapter"))
    func theAdapterEndsWhenStdinClosesWithoutWaitingForMediaRemote() async throws {
        let framework = URL(fileURLWithPath: try #require(Self.builtFramework))
        let command = try #require(AdapterCommand.stream(framework: framework))
        let recorder = ChildRecorder()
        let child = try PosixAdapterLauncher(timing: Self.eofOnly).launch(command, events: recorder.events)

        // Straight away, whether or not the stream's run loop has started.
        child.stop()

        // A clean exit long before SIGTERM's turn: stdin's EOF ended it.
        #expect(try await recorder.waitForExit(within: .seconds(5)) == .exited(0))
        #expect(groupIsGone(child.pid))
    }

    @Test(.enabled(if: builtFramework != nil, "REBRAB_ADAPTER_FRAMEWORK names no built adapter"))
    func theRealAdapterIgnoresAModulePlantedOnPERL5LIB() async throws {
        let framework = URL(fileURLWithPath: try #require(Self.builtFramework))
        var command = try #require(AdapterCommand.stream(framework: framework))
        let planted = try plantedStrict()
        defer { try? FileManager.default.removeItem(at: planted.folder) }
        command.environment["PERL5LIB"] = hostileLibraryPath(to: planted.folder)
        let recorder = ChildRecorder()
        let child = try PosixAdapterLauncher(timing: Self.eofOnly).launch(command, events: recorder.events)

        child.stop()

        #expect(try await recorder.waitForExit(within: .seconds(5)) == .exited(0))
        #expect(!FileManager.default.fileExists(atPath: planted.marker.path(percentEncoded: false)))
    }

    @Test(.enabled(if: expectsStream, "REBRAB_ADAPTER_EXPECT_STREAM=1 isn't set"))
    func theAdapterStreamsThenEndsWhenStdinCloses() async throws {
        let framework = URL(fileURLWithPath: try #require(Self.builtFramework))
        let command = try #require(AdapterCommand.stream(framework: framework))
        let recorder = ChildRecorder()
        let child = try PosixAdapterLauncher(timing: Self.eofOnly).launch(command, events: recorder.events)
        try await recorder.waitForLines(1)
        let first = try JSONSerialization.jsonObject(with: Data(recorder.lines[0].utf8)) as? [String: Any]
        #expect(first?["type"] as? String == "data")

        child.stop()

        #expect(try await recorder.waitForExit(within: .seconds(3)) == .exited(0))
        #expect(groupIsGone(child.pid))
    }

    @MainActor
    @Test(.enabled(if: builtFramework != nil, "REBRAB_ADAPTER_FRAMEWORK names no built adapter"))
    func theSupervisorLeavesNoChildAfterSleepOrStop() async throws {
        let framework = URL(fileURLWithPath: try #require(Self.builtFramework))
        let command = try #require(AdapterCommand.stream(framework: framework))
        let supervisor = AdapterSupervisor(command: command, codeCheck: .skipped)

        supervisor.start()
        guard case let .running(first) = supervisor.state else {
            Issue.record("not running: \(supervisor.state)")
            return
        }
        supervisor.systemWillSleep()
        #expect(await processEnds(first))
        supervisor.systemDidWake()
        guard case let .running(second) = supervisor.state else {
            Issue.record("not running after wake: \(supervisor.state)")
            return
        }
        #expect(second != first)
        supervisor.stop()

        #expect(await processEnds(second))
        #expect(groupIsGone(first) && groupIsGone(second))
        #expect(supervisor.failures == 0)
    }

    @Test func aMissingExecutableThrows() {
        let command = AdapterCommand(executable: "/nonexistent/perl", arguments: [], environment: [:])

        #expect(throws: AdapterLaunchError(code: ENOENT)) {
            try PosixAdapterLauncher().launch(command, events: ChildRecorder().events)
        }
    }
}

/// True when no process is left in the group `pgid`.
func groupIsGone(_ pgid: pid_t) -> Bool {
    killpg(pgid, 0) == -1 && errno == ESRCH
}

/// Waits up to 2 s for `pid` to be gone. A killed orphan is reaped by launchd.
func processEnds(_ pid: pid_t) async -> Bool {
    for _ in 0 ..< 200 {
        if kill(pid, 0) == -1, errno == ESRCH { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}

/// Records one child's events from its private threads.
final class ChildRecorder: Sendable {
    struct Snapshot {
        var lines: [String] = []
        var diagnostics: [String] = []
        var dropped = 0
        var exit: AdapterExit?
        var linesAtExit = 0
        var diagnosticsAtExit: [String] = []
    }

    struct TimedOut: Error {}

    private let snapshot = Mutex(Snapshot())

    var events: AdapterChildEvents {
        AdapterChildEvents(
            line: { line in self.snapshot.withLock { $0.lines.append(String(decoding: line, as: UTF8.self)) } },
            droppedLine: { self.snapshot.withLock { $0.dropped += 1 } },
            diagnostic: { text in self.snapshot.withLock { $0.diagnostics.append(text) } },
            exit: { exit in
                self.snapshot.withLock { snapshot in
                    snapshot.exit = exit
                    snapshot.linesAtExit = snapshot.lines.count
                    snapshot.diagnosticsAtExit = snapshot.diagnostics
                }
            }
        )
    }

    var lines: [String] { snapshot.withLock { $0.lines } }
    var diagnostics: [String] { snapshot.withLock { $0.diagnostics } }
    var dropped: Int { snapshot.withLock { $0.dropped } }
    var linesAtExit: Int { snapshot.withLock { $0.linesAtExit } }
    var diagnosticsAtExit: [String] { snapshot.withLock { $0.diagnosticsAtExit } }

    func waitFor(within limit: Duration = .seconds(10), _ condition: (Snapshot) -> Bool) async throws {
        let deadline = ContinuousClock.now + limit
        while !snapshot.withLock({ condition($0) }) {
            guard ContinuousClock.now < deadline else { throw TimedOut() }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func waitForLines(_ count: Int, within limit: Duration = .seconds(10)) async throws {
        try await waitFor(within: limit) { $0.lines.count >= count }
    }

    func waitForExit(within limit: Duration) async throws -> AdapterExit? {
        try await waitFor(within: limit) { $0.exit != nil }
        return snapshot.withLock { $0.exit }
    }
}
