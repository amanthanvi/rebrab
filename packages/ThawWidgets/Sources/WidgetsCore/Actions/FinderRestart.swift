//
//  FinderRestart.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// What restarting Finder does to the processes, so the order of it is tested without touching Finder.
@MainActor
protocol FinderProcessControlling: AnyObject {
    /// The process IDs of Finder now.
    func runningProcessIDs() -> Set<pid_t>
    /// Asks the process to quit.
    func terminate(_ pid: pid_t)
    func forceTerminate(_ pid: pid_t)
    /// Opens Finder without bringing it to the front.
    func launch() async
}

/// Quits Finder and starts it again, only reporting success when the old Finder is gone and a new one is running.
///
/// Finder's launch agent restarts it only after a crash, not a clean quit, so it is started again here. The
/// processes that were running are tracked by number: "no Finder is running" would also be true of a new
/// one that hadn't started yet, and false of an old one still on its way out.
enum FinderRestart {
    /// How long a polite quit is given before it is forced, and how long the forced one is given.
    static let patience: Duration = .seconds(2)
    static let forcedPatience: Duration = .seconds(3)
    static let launchPatience: Duration = .seconds(5)
    private static let step: Duration = .milliseconds(50)

    @MainActor
    static func run(
        _ control: any FinderProcessControlling,
        pause: @escaping (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) async -> Bool {
        let originals = control.runningProcessIDs()
        for pid in originals { control.terminate(pid) }
        if await !waitUntilGone(originals, control: control, for: patience, pause: pause) {
            for pid in control.runningProcessIDs().intersection(originals) { control.forceTerminate(pid) }
            guard await waitUntilGone(originals, control: control, for: forcedPatience, pause: pause) else { return false }
        }
        // The launch agent may already have started a new one, which is as good as starting it here.
        if await !hasNewFinder(replacing: originals, control: control, for: .zero, pause: pause) {
            await control.launch()
            return await hasNewFinder(replacing: originals, control: control, for: launchPatience, pause: pause)
        }
        return true
    }

    @MainActor
    private static func waitUntilGone(
        _ originals: Set<pid_t>,
        control: any FinderProcessControlling,
        for limit: Duration,
        pause: (Duration) async -> Void
    ) async -> Bool {
        var waited: Duration = .zero
        while !control.runningProcessIDs().isDisjoint(with: originals) {
            guard waited < limit else { return false }
            await pause(step)
            waited += step
        }
        return true
    }

    @MainActor
    private static func hasNewFinder(
        replacing originals: Set<pid_t>,
        control: any FinderProcessControlling,
        for limit: Duration,
        pause: (Duration) async -> Void
    ) async -> Bool {
        var waited: Duration = .zero
        while control.runningProcessIDs().subtracting(originals).isEmpty {
            guard waited < limit else { return false }
            await pause(step)
            waited += step
        }
        return true
    }
}
