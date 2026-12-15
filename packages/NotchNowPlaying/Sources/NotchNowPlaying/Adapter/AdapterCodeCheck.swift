//
//  AdapterCodeCheck.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Security
import Synchronization

/// Checks the code an adapter command runs before each launch (ADR 0016 §4).
///
/// Perl loads whatever framework and script it is pointed at, so before each launch the
/// framework's whole signature, its sealed `mediaremote-adapter.pl` included, must be
/// valid and anchored to the app's own team, the command must run `/usr/bin/perl` with the
/// fixed prologue and then that framework's own script, in the clean environment
/// (`AdapterCommand.isCleanEnvironment`), and `/usr/bin/perl` must be Apple's.
/// The interpreter lives on the sealed system volume, so once it passes it isn't checked
/// again in this process; the framework is checked on every launch.
///
/// This detects tampering at rest. It can't stop a writer that swaps the files between the
/// check and perl loading them, since perl isn't library-validated; an installed app's
/// bundle relies on macOS App Management for that.
public struct AdapterCodeCheck: Sendable {
    /// True for the check that checks nothing, which the module logs at start.
    public let isSkipped: Bool
    /// What a passing check vouched for, for the log, such as the team and identifier.
    public let summary: String
    private let verify: @Sendable (AdapterCommand) throws -> Void

    public init(isSkipped: Bool = false, summary: String = "", verify: @escaping @Sendable (AdapterCommand) throws -> Void) {
        self.isSkipped = isSkipped
        self.summary = summary
        self.verify = verify
    }

    /// Throws `AdapterCodeCheckError` when the command's code doesn't pass.
    public func callAsFunction(_ command: AdapterCommand) throws {
        try verify(command)
    }

    /// No check. Only for builds without a team (`CODE_SIGNING_ALLOWED=NO`) and tests.
    public static let skipped = AdapterCodeCheck(isSkipped: true) { _ in }

    /// The only interpreter the adapter runs in.
    public static let interpreter = "/usr/bin/perl"

    /// The command must run `/usr/bin/perl`, Apple's `com.apple.perl`, with the fixed prologue
    /// and then the framework's own script, in the clean environment, and the framework must
    /// be signed by `team` as `frameworkIdentifier` under an Apple-issued certificate.
    public static func signed(team: String, frameworkIdentifier: String) -> AdapterCodeCheck {
        AdapterCodeCheck(summary: "team \(team), \(frameworkIdentifier), interpreter com.apple.perl") { command in
            guard command.executable == interpreter else {
                throw AdapterCodeCheckError(subject: "the command", reason: "doesn't run \(interpreter)")
            }
            guard let framework = command.framework else {
                throw AdapterCodeCheckError(subject: "the command", reason: "names no framework")
            }
            // Perl must run the fixed prologue, then the checked framework's own script
            // against that framework.
            let leading = AdapterCommand.leadingArguments(framework: framework)
            guard Array(command.arguments.prefix(leading.count)) == leading else {
                throw AdapterCodeCheckError(subject: "the command", reason: "doesn't run the checked framework's script")
            }
            // PERL5OPT and the like act before the prologue's BEGIN block, so the
            // environment is part of what is checked.
            guard AdapterCommand.isCleanEnvironment(command.environment) else {
                throw AdapterCodeCheckError(subject: "the command", reason: "doesn't run in the adapter's clean environment")
            }
            guard let frameworkRequirement = teamRequirement(team: team, identifier: frameworkIdentifier),
                  let interpreterRequirement = appleRequirement(identifier: "com.apple.perl")
            else {
                throw AdapterCodeCheckError(subject: "the requirement", reason: "has a malformed team or identifier")
            }
            try validateInterpreter(URL(fileURLWithPath: interpreter), requirement: interpreterRequirement)
            try validate(framework, requirement: frameworkRequirement)
        }
    }

    static func teamRequirement(team: String, identifier: String) -> String? {
        guard team.wholeMatch(of: /[A-Z0-9]{10}/) != nil, isPlain(identifier) else { return nil }
        return #"anchor apple generic and certificate leaf[subject.OU] = "\#(team)" and identifier "\#(identifier)""#
    }

    static func appleRequirement(identifier: String) -> String? {
        guard isPlain(identifier) else { return nil }
        return #"anchor apple and identifier "\#(identifier)""#
    }

    /// A bundle-ID-shaped string, so it can't change the requirement around it.
    private static func isPlain(_ identifier: String) -> Bool {
        identifier.wholeMatch(of: /[A-Za-z0-9.\-]+/) != nil
    }

    /// Interpreters that passed, by path and requirement, for the life of the process. Only
    /// passes are kept, so a failure is checked again at the next launch, as when the module
    /// is switched off and on.
    private static let passedInterpreters = Mutex<Set<String>>([])
    /// How many times an interpreter was actually validated, for tests.
    static let interpreterValidations = Mutex(0)

    /// Validates an interpreter on the sealed system volume, at most once per process once it
    /// passes. `signed` calls it only for `/usr/bin/perl`.
    static func validateInterpreter(_ url: URL, requirement text: String) throws {
        let key = "\(url.path(percentEncoded: false))\n\(text)"
        if passedInterpreters.withLock({ $0.contains(key) }) {
            return
        }
        interpreterValidations.withLock { $0 += 1 }
        try validate(url, requirement: text)
        _ = passedInterpreters.withLock { $0.insert(key) }
    }

    private static func validate(_ url: URL, requirement text: String) throws {
        let subject = url.lastPathComponent
        var code: SecStaticCode?
        var status = SecStaticCodeCreateWithPath(url as CFURL, [], &code)
        guard status == errSecSuccess, let code else {
            throw AdapterCodeCheckError(subject: subject, reason: "can't be read (\(status))")
        }
        var requirement: SecRequirement?
        status = SecRequirementCreateWithString(text as CFString, [], &requirement)
        guard status == errSecSuccess, let requirement else {
            throw AdapterCodeCheckError(subject: subject, reason: "has no usable requirement (\(status))")
        }
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures)
        status = SecStaticCodeCheckValidity(code, flags, requirement)
        guard status == errSecSuccess else {
            throw AdapterCodeCheckError(subject: subject, reason: "failed its signature check (\(status))")
        }
    }
}

/// The adapter's code didn't pass `AdapterCodeCheck`.
public struct AdapterCodeCheckError: Error, Equatable, CustomStringConvertible {
    public var subject: String
    public var reason: String

    public init(subject: String, reason: String) {
        self.subject = subject
        self.reason = reason
    }

    public var description: String {
        "\(subject) \(reason)"
    }
}
