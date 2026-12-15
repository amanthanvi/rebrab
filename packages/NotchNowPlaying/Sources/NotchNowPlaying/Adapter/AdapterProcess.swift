//
//  AdapterProcess.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Darwin
import Foundation

/// The program, arguments and environment for one MediaRemote adapter child (ADR 0016 §4).
public struct AdapterCommand: Sendable, Equatable {
    public var executable: String
    public var arguments: [String]
    /// The child's whole environment. Nothing is inherited from Rebrab, so variables such
    /// as `PERL5OPT`, `PERL5LIB` or `DYLD_*` can't reach the adapter.
    public var environment: [String: String]
    /// The adapter framework the command runs, which `AdapterCodeCheck` verifies.
    public var framework: URL?

    public init(executable: String, arguments: [String], environment: [String: String], framework: URL? = nil) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.framework = framework
    }
}

public extension AdapterCommand {
    /// The framework's name in `Contents/Frameworks`.
    static let frameworkName = "MediaRemoteAdapter.framework"

    /// The stream command for the adapter embedded in `bundle`, or nil when the bundle has
    /// none, as under `swift test`. It runs
    /// `/usr/bin/perl <perlPrologue> <script> <framework> stream <options>` with only `PATH`,
    /// `HOME`, `TMPDIR` and `perlEnvironment` set.
    static func stream(in bundle: Bundle = .main, options: [String] = []) -> AdapterCommand? {
        guard let frameworks = bundle.privateFrameworksURL else { return nil }
        return stream(framework: frameworks.appending(path: frameworkName), options: options)
    }

    /// The stream command for the adapter framework at `framework`, or nil when its Perl
    /// script isn't there.
    static func stream(framework: URL, options: [String] = []) -> AdapterCommand? {
        let leading = leadingArguments(framework: framework)
        guard FileManager.default.isReadableFile(atPath: scriptPath(framework: framework)) else { return nil }
        return AdapterCommand(
            executable: "/usr/bin/perl",
            arguments: leading + ["stream"] + options,
            environment: cleanEnvironment(),
            framework: framework
        )
    }
}

public extension AdapterCommand {
    /// The fixed `PATH` every adapter command runs with.
    static let cleanPath = "/usr/bin:/bin:/usr/sbin:/sbin"

    /// The whole environment of every adapter command: `PATH`, `HOME`, `TMPDIR` and
    /// `perlEnvironment`. Nothing else, so `PERL5OPT` (which acts before the prologue's
    /// `BEGIN` block), `PERL5LIB` and `DYLD_*` can't reach perl.
    static func cleanEnvironment() -> [String: String] {
        [
            "PATH": cleanPath,
            "HOME": NSHomeDirectory(),
            "TMPDIR": NSTemporaryDirectory(),
        ].merging(perlEnvironment) { _, new in new }
    }

    /// Whether environment is one `cleanEnvironment()` builds: exactly its keys, with `PATH`
    /// and both of `perlEnvironment`'s switches at their fixed values. `AdapterCodeCheck`
    /// refuses any other, since the prologue can't undo what the environment does first.
    static func isCleanEnvironment(_ environment: [String: String]) -> Bool {
        Set(environment.keys) == Set(["PATH", "HOME", "TMPDIR"]).union(perlEnvironment.keys)
            && environment["PATH"] == cleanPath
            && perlEnvironment.allSatisfy { environment[$0.key] == $0.value }
    }
}

public extension AdapterCommand {
    /// Apple's switches (`perlmacosx.pod`) that stop libperl reading
    /// `/Library/Perl/<version>/PrependToPath` and `AppendToPath` into `@INC`. Both files
    /// sit outside SIP and App Management and are read before any `BEGIN` block runs.
    static let perlEnvironment = [
        "NO_PERL_PREPENDTOPATH": "1",
        "NO_PERL_APPENDTOPATH": "1",
    ]

    /// Perl's options and program ahead of the adapter's script.
    ///
    /// - `-f` skips the site library's `sitecustomize.pl` (this perl, 5.34.1, is built without
    ///   it, so this is a second guard).
    /// - The `BEGIN` block keeps only the entries of `@INC` that are exactly
    ///   `/System/Library/Perl/[Extras/]<version>[/darwin-thread-multi-2level]`, and no code
    ///   refs. Apple's perl searches `/Library/Perl` and `/Network/Library/Perl` first, which
    ///   neither SIP nor App Management protects, and an anchored match also refuses a path
    ///   that climbs out of `/System` through `..`, as a `PERL5LIB` entry could. With
    ///   `perlEnvironment` set, what remains is `/System/Library/Perl/5.34` and its arch
    ///   directory, which hold every module the script loads.
    /// - The script must be a readable file, or perl dies with "cannot read" and a non-zero
    ///   exit; then `do` runs it. Only `$@` is checked after, because the script's last
    ///   statement evaluates false.
    ///
    /// The program has no apostrophe, so it can be pasted into a single-quoted shell string.
    static let perlPrologue = [
        "-f",
        "-e",
        #"BEGIN { @INC = grep { !ref && m{\A/System/Library/Perl/(?:Extras/)?\d+\.\d+(?:/darwin-thread-multi-2level)?\z} } @INC } my $s = shift; -f $s && -r _ or die "cannot read $s\n"; do $s; die $@ if $@"#,
        "--",
    ]
}

extension AdapterCommand {
    /// The prologue, the script inside `framework`, then `framework` itself: the arguments
    /// every adapter command starts with, which the code check compares exactly.
    static func leadingArguments(framework: URL) -> [String] {
        perlPrologue + [scriptPath(framework: framework), framework.path(percentEncoded: false)]
    }

    static func scriptPath(framework: URL) -> String {
        framework.appending(path: "Resources/mediaremote-adapter.pl").path(percentEncoded: false)
    }
}

/// How an adapter child ended.
public enum AdapterExit: Sendable, Equatable, CustomStringConvertible {
    case exited(Int32)
    case signaled(Int32)
    /// The child was gone before Rebrab could read how it ended, as when something else
    /// in the process reaped it.
    case unknown

    public var description: String {
        switch self {
        case let .exited(code): "exit \(code)"
        case let .signaled(signal): "signal \(signal)"
        case .unknown: "unknown status"
        }
    }
}

/// What a child reports, in order, on one private queue per child.
public struct AdapterChildEvents: Sendable {
    /// One line of standard output without its newline. Output after the last newline
    /// is never delivered, since a cut-off JSON line can't be read.
    public var line: @Sendable (Data) -> Void
    /// A standard output line over the limit was dropped. A reader that keeps state
    /// across lines, such as the stream's diffs, should resync by restarting the stream.
    public var droppedLine: @Sendable () -> Void
    /// One line of standard error, cut to 1 KiB.
    public var diagnostic: @Sendable (String) -> Void
    /// Called once, after the child is reaped and both of its pipes have been read to the
    /// end, so every line comes first. If something outside the child's group still holds
    /// a pipe, the exit is delivered after 1 s anyway.
    public var exit: @Sendable (AdapterExit) -> Void

    public init(
        line: @escaping @Sendable (Data) -> Void,
        droppedLine: @escaping @Sendable () -> Void = {},
        diagnostic: @escaping @Sendable (String) -> Void,
        exit: @escaping @Sendable (AdapterExit) -> Void
    ) {
        self.line = line
        self.droppedLine = droppedLine
        self.diagnostic = diagnostic
        self.exit = exit
    }
}

/// A running adapter child.
public protocol AdapterChild: AnyObject, Sendable {
    var pid: pid_t { get }
    /// Starts ending the child and returns at once. Closes its stdin, which ends the
    /// adapter's stream; if it is still running after the grace period, sends SIGTERM to
    /// its process group, then SIGKILL after the kill delay. Calling it again does nothing.
    func stop()
}

/// Starts adapter children.
public protocol AdapterLaunching: Sendable {
    /// Starts `command` as a child. Throws when it can't be started.
    func launch(_ command: AdapterCommand, events: AdapterChildEvents) throws -> any AdapterChild
}

/// A child couldn't be started; `code` is the `errno` value.
public struct AdapterLaunchError: Error, Equatable, CustomStringConvertible {
    public var code: Int32

    public init(code: Int32) {
        self.code = code
    }

    public var description: String {
        "\(String(cString: strerror(code))) (\(code))"
    }
}

/// The waits in a child's stop.
public struct AdapterStopTiming: Sendable, Equatable {
    /// From closing stdin to SIGTERM.
    public var grace: Duration
    /// From SIGTERM to SIGKILL.
    public var killAfter: Duration

    /// ADR 0016 §4: SIGKILL 2 s after SIGTERM.
    public static let standard = AdapterStopTiming(grace: .milliseconds(500), killAfter: .seconds(2))

    public init(grace: Duration, killAfter: Duration) {
        self.grace = grace
        self.killAfter = killAfter
    }
}
