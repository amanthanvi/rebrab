//
//  Delivery.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// What rebrabctl does between handing a URL to LaunchServices and exiting, and what it says about it.
///
/// Rebrab learns who sent a URL from the Apple Event's sender token, and looks it up when the event arrives.
/// A process that has already exited can't be looked up (ESRCH), so a command that needs its sender
/// (`authorize`, `set`, and the rest of the approved commands) used to be ignored with "Cannot identify
/// the sender" (#133). Staying alive for a moment after the URL is accepted keeps the sender there to be looked up.
///
/// Measured on a signed Debug build (2026-11-28, idle and under 12 busy loops): the event reaches
/// Rebrab's handler 52 to 90 ms after rebrabctl starts, about when it used to exit. A sender that stayed
/// alive 25 s was identified. This is a baseline, not a guarantee: Rebrab handles the event on its main
/// thread, so a busy app can take longer, and the person may still be asked.
enum Delivery {
    /// How long a command that needs its sender stays alive once LaunchServices accepted the URL, about 30 times the
    /// slowest delivery measured.
    static let linger: TimeInterval = 3

    /// What Rebrab does with a request that needs approval, said in place of anything that sounds like success.
    static let approvalNote = "Rebrab will ask for approval if needed"

    /// The signed builds a command that needs its sender may be sent to, in the order they are tried. The release
    /// build and the Debug `.dev` build share an instance lock, so at most one runs. The unsigned test build is never
    /// a default: a request names it with `--build`.
    static let signedBuilds = ["com.amanthanvi.rebrab", "com.amanthanvi.rebrab.dev"]

    /// A running app, reduced to what picking a target needs.
    struct RunningBuild: Equatable {
        let bundleIdentifier: String
        let bundleURL: URL
    }

    /// The running signed build a command that needs its sender goes to, or nil when none runs. Such a command is
    /// never opened without a running build: letting LaunchServices pick would start whichever build it prefers,
    /// and a request to one that isn't running is better refused than answered by a fresh launch.
    static func target(among running: [RunningBuild]) -> RunningBuild? {
        signedBuilds.lazy.compactMap { id in running.first { $0.bundleIdentifier == id } }.first
    }

    /// Whether a command may start Rebrab when it isn't running: only those that need no sender (`search`,
    /// `open-settings`, `toggle-*`), which are harmless to a fresh launch.
    static func launchesWhenNotRunning(host: String) -> Bool {
        !needsSender(host: host)
    }

    /// What it says when a command that needs its sender finds no running build.
    static let notRunningMessage = "not running: Rebrab (start it first; this command doesn't launch it)"

    /// Rebrab's approval belongs to the person who runs it. A request made as root would be identified as
    /// root's tool, and asked of a person who didn't run it.
    static func refusesEffectiveUser(_ euid: uid_t) -> Bool {
        euid == 0
    }

    static let rootRefusal = "rebrabctl: refusing to run as root. Rebrab's approvals belong to the person who runs it; run rebrabctl as that user."

    /// Whether Rebrab must identify the sender of a command's URL: the approved commands, `authorize`, and the
    /// restore forward, which only a trusted sender can send.
    static func needsSender(host: String) -> Bool {
        let command = Command.all.first { $0.host == host }
        return command?.needsAuth == true || host == "authorize" || host == "restore-per-app-hides"
    }

    /// Stays alive for the linger when the URL was accepted and its command needs the sender.
    /// The sleep is a parameter so a test waits for nothing.
    static func wait(
        opened: Bool,
        needsSender: Bool,
        sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
    ) {
        guard opened, needsSender else { return }
        sleep(linger)
    }

    /// The line rebrabctl prints. It says only that the URL was handed over: Rebrab's decision comes
    /// later, and may be a dialog or a refusal.
    static func message(url: String, opened: Bool, needsSender: Bool) -> String {
        guard opened else { return "undeliverable: \(url)" }
        return needsSender ? "sent: \(url); \(approvalNote)" : "sent: \(url)"
    }
}
