//
//  RestoreFlag.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarControl
import MenuBarModel
import ThawModuleKit

/// `Rebrab --restore-per-app-hides`: the restore flag the Homebrew cask's
/// uninstall step runs (ADR 0014, Journal and Writer).
///
/// The grants belong to the app, so the app does the restore. Homebrew also
/// runs it on `brew reinstall` and `brew upgrade`, so it undoes only Per-app
/// hides; the next launch reapplies the layout.
///
/// A running instance of this same build is asked to do it, through the
/// `rebrab://restore-per-app-hides` URL sent to that instance's own bundle:
/// it undoes its Per-app hides, releases the mechanism lock and quits. One
/// that does not quit within 5 s is given up on, and this process takes the
/// lock and restores itself. The development and release builds each answer
/// only for themselves.
@MainActor
enum RestoreFlag {
    nonisolated static let argument = "--restore-per-app-hides"
    nonisolated static let urlHost = "restore-per-app-hides"
    /// How long a running instance has to answer before this process restores itself.
    nonisolated static let forwardTimeout: Duration = .seconds(5)

    static var isRequested: Bool {
        isRequested(in: ProcessInfo.processInfo.arguments)
    }

    nonisolated static func isRequested(in arguments: [String]) -> Bool {
        arguments.contains(argument)
    }

    /// The URL a forward sends, naming the build it is for.
    nonisolated static func forwardURL(for bundleIdentifier: String) -> URL? {
        var components = URLComponents()
        components.scheme = "rebrab"
        components.host = urlHost
        components.queryItems = [URLQueryItem(name: "build", value: bundleIdentifier)]
        return components.url
    }

    /// Whether url asks this build to restore: the right host, and exactly one `build` query item matching this build.
    nonisolated static func isForward(_ url: URL, toBuild ownBundleIdentifier: String?) -> Bool {
        guard url.scheme?.lowercased() == "rebrab",
              url.host == urlHost,
              let ownBundleIdentifier,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              items.count == 1,
              items[0].name == "build",
              items[0].value == ownBundleIdentifier
        else { return false }
        return true
    }

    /// Runs the flag and exits. Called before any scene, menu bar item or setup.
    static func run() -> Never {
        let own = Bundle.main.bundleIdentifier ?? "com.amanthanvi.rebrab"
        let instance = instanceToForwardTo(own: own)
        if let running = instance, let appURL = running.bundleURL {
            if forward(to: running, at: appURL, own: own) {
                print("Rebrab: the running instance quit. Verifying the remaining Per-app changes.")
                // Replays anything its restore left, under the lock it released.
                let report = MenuBarMechanism.shared.restorePerAppHidesNow()
                finish(report)
            }
            print("Rebrab: the running instance did not answer within \(forwardTimeout); restoring here.")
        }
        finish(MenuBarMechanism.shared.restorePerAppHidesNow())
    }

    private static func finish(_ report: MenuBarController.RestoreReport) -> Never {
        let replayed = report.tracked?.replayed.count ?? 0
        if report.completionProblems.isEmpty {
            print("Rebrab: undid \(replayed) Per-app hide(s).")
            exit(0)
        }
        FileHandle.standardError.write(Data("Rebrab: restore incomplete. Check menu bar managers and file access, then try again.\n".utf8))
        exit(1)
    }

    /// The running instance to hand the restore to. Nil under a Debug write scope: the instance is another copy of this build,
    /// which may not be limited by this scope, and a forward would make it restore every journaled app. The restore then runs
    /// here, scoped (`MenuBarMechanism.restorePerAppHidesNow`); that instance isn't asked to quit.
    static func instanceToForwardTo(
        own: String,
        isRestricted: Bool = TestingWriteScope.isRestricted,
        find: @MainActor (String) -> NSRunningApplication? = findOtherInstance(for:)
    ) -> NSRunningApplication? {
        guard !isRestricted else { return nil }
        return find(own)
    }

    static func findOtherInstance(for own: String) -> NSRunningApplication? {
        let me = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: own)
            .filter { $0.processIdentifier != me && !$0.isTerminated }
        // The instance itself, not its Settings process, which runs the same executable as its child.
        let pids = Set(others.map(\.processIdentifier))
        return others.first { app in
            guard let parent = ProcessTable.entry(for: app.processIdentifier)?.parentProcessIdentifier else { return true }
            return !pids.contains(parent)
        }
    }

    /// Sends the forward to the running instance and waits for it to quit.
    private static func forward(to running: NSRunningApplication, at appURL: URL, own: String) -> Bool {
        guard let url = forwardURL(for: own) else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.createsNewApplicationInstance = false
        NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: configuration)
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if running.isTerminated { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return running.isTerminated
    }

    /// Who may send the forward: a separate, non-child process of this build (the flag process)
    /// or rebrabctl, both signed by the same non-empty team identifier.
    ///
    /// Derives this process's team exclusively from verified running code (`ownSigning`); fails closed on `.noTeam` or `.unverified`.
    static func isTrusted(
        _ sender: SettingsURISender?,
        ownProcessIdentifier: pid_t = ProcessInfo.processInfo.processIdentifier,
        parentProcessIdentifier: (pid_t) -> pid_t? = { ProcessTable.entry(for: $0)?.parentProcessIdentifier },
        ownSigning: () -> AnchoredTeam.OwnSigning = { AnchoredTeam.ofThisProcess() }
    ) -> Bool {
        guard let sender,
              let senderPID = sender.replyAddress.processIdentifier,
              senderPID > 0,
              senderPID != ownProcessIdentifier,
              let parentPID = parentProcessIdentifier(senderPID),
              parentPID != ownProcessIdentifier,
              [Bundle.main.bundleIdentifier, "com.amanthanvi.rebrab.ctl"].contains(sender.bundleIdentifier),
              let team = sender.teamIdentifier, !team.isEmpty,
              let ownTeam = ownTeamIdentifier(from: ownSigning()), !ownTeam.isEmpty
        else { return false }
        return team == ownTeam
    }

    /// Derives this process's team exclusively from verified running code; fails closed on `.noTeam` or `.unverified`.
    nonisolated static func ownTeamIdentifier(
        from ownSigning: AnchoredTeam.OwnSigning = AnchoredTeam.ofThisProcess()
    ) -> String? {
        guard case let .team(team) = ownSigning, !team.isEmpty else { return nil }
        return team
    }

    /// The running instance's side of a URL: true when url was the forward,
    /// answered (undo Per-app hides, then quit, which releases the lock and
    /// drops any Standard assertion) or refused for an untrusted sender.
    static func answersForward(
        _ url: URL,
        sender: SettingsURISender?,
        onTrusted: @escaping @MainActor () -> Void = {
            Task { @MainActor in await MenuBarControlSession.shared.restorePerAppHidesAndQuit() }
        }
    ) -> Bool {
        guard isForward(url, toBuild: Bundle.main.bundleIdentifier) else { return false }
        guard isTrusted(sender) else {
            DiagLog(category: "RestoreFlag").warning("Ignoring a restore request from an untrusted sender")
            return true
        }
        onTrusted()
        return true
    }
}
