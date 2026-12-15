//
//  ActiveSpaceWatcher.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import ThawModuleKit
import TriggersCore

/// The desktops Rebrab reports. Rebrab reads Spaces through private window server calls and this module makes
/// none: it asks for the report with a rebrab:// request when a trigger needs it, hears each change after that,
/// and says when it is done. Until a report arrives, after the last trigger that needs it is gone, and while
/// Rebrab isn't running, the reading is missing and the condition can't be told.
///
/// Rebrab can quit or crash while the module runs on. The report is dropped when its last process terminates, and
/// asked for again when it launches. Rebrab's Settings window is a second process with the same bundle ID, so
/// one of them quitting while another runs only asks again, and one launching as the child of a running one asks nothing. It also asks again when the Mac wakes.
@MainActor
final class ActiveSpaceWatcher {
    private let center: NotificationCenter
    private let workspaceCenter: NotificationCenter
    private let hostBundleIdentifier: String?
    private let send: (URL) -> Void
    private let runningProcesses: (String) -> Set<pid_t>
    private let parentOf: (pid_t) -> pid_t?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    /// Rebrab's own starts and quits, from the running list; it lives from start() to stop().
    private var runningApplications: RunningApplicationsWatcher?
    private let readRunningApplications: @MainActor () -> Set<RunningApplicationsWatcher.Process>

    /// - Parameters:
    ///   - center: Rebrab's report travels between processes, so this is the distributed center unless a test
    ///     supplies its own.
    ///   - workspaceCenter: Where Rebrab launching and quitting is heard.
    ///   - send: Sends a rebrab:// request to Rebrab, which checks who sent it.
    ///   - runningProcesses: The processes now running with a bundle ID.
    ///   - parentOf: A process's parent, nil when it can't be looked up.
    ///   - runningApplications: The running list Rebrab's own starts and quits are read from.
    init(
        center: NotificationCenter = DistributedNotificationCenter.default(),
        workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        hostBundleIdentifier: String? = ModuleLaunchEnvironment.hostBundleIdentifier(),
        runningProcesses: @escaping (String) -> Set<pid_t> = { bundle in
            Set(NSRunningApplication.runningApplications(withBundleIdentifier: bundle).filter { !$0.isTerminated }.map(\.processIdentifier))
        },
        parentOf: @escaping (pid_t) -> pid_t? = HostProcess.parent(of:),
        runningApplications: @escaping @MainActor () -> Set<RunningApplicationsWatcher.Process> = { RunningApplicationsWatcher.running() },
        send: @escaping (URL) -> Void
    ) {
        readRunningApplications = runningApplications
        self.runningProcesses = runningProcesses
        self.parentOf = parentOf
        self.center = center
        self.workspaceCenter = workspaceCenter
        self.hostBundleIdentifier = hostBundleIdentifier
        self.send = send
    }

    /// Listens for reports, then asks Rebrab for the current one. A report with a version this build doesn't read
    /// counts as no report.
    func start(onReport: @escaping @MainActor (SpacesReading?) -> Void) {
        guard observers.isEmpty, let host = hostBundleIdentifier else { return }
        observers.append((center, center.addObserver(
            forName: ActiveSpaceReport.reportNotificationName(hostBundleIdentifier: host), object: nil, queue: .main
        ) { note in
            let report = ActiveSpaceReport(userInfo: note.userInfo)
            MainActor.assumeIsolated { onReport(report.map(Self.reading)) }
        }))
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append((workspaceCenter, workspaceCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let bundle = app?.bundleIdentifier
                let pid = app?.processIdentifier
                let launched = note.name == NSWorkspace.didLaunchApplicationNotification
                MainActor.assumeIsolated {
                    guard bundle == host else { return }
                    self?.hostProcess(launched: launched, pid: pid, host: host, onReport: onReport)
                }
            }))
        }
        // NSWorkspace posts no launch or quit notice for an app with LSUIElement, which Rebrab is, so the running list
        // is watched too (#210). A host that does get the notices is heard twice, which only asks for the report again.
        let watcher = RunningApplicationsWatcher(read: readRunningApplications) { [weak self] launched, quit in
            for process in launched where process.bundleIdentifier == host {
                self?.hostProcess(launched: true, pid: process.pid, host: host, onReport: onReport)
            }
            for process in quit where process.bundleIdentifier == host {
                self?.hostProcess(launched: false, pid: process.pid, host: host, onReport: onReport)
            }
        }
        watcher.start()
        runningApplications = watcher
        // Asked again when the Mac wakes, so a report that arrived while it slept, or a forged one, is replaced by the real one.
        observers.append((workspaceCenter, workspaceCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.send(ThawCommands.watchSpaces()) }
        }))
        send(ThawCommands.watchSpaces())
    }

    /// Reads the running list again now, as a change to it does; for tests.
    func refreshRunningApplications() {
        runningApplications?.refresh()
    }

    /// A Rebrab process started or quit.
    private func hostProcess(launched: Bool, pid: pid_t?, host: String, onReport: @MainActor (SpacesReading?) -> Void) {
        let others = runningProcesses(host).subtracting([pid ?? -1])
        if launched {
            // A main Rebrab needs to hear the request again, whether or not an older one is still running.
            // Its Settings window, a child of a running Rebrab, changes nothing.
            if HostProcess.isMain(parent: pid.flatMap(parentOf), runningHostProcesses: others) {
                send(ThawCommands.watchSpaces())
            }
        } else if others.isEmpty {
            onReport(nil)
        } else {
            // Rebrab's Settings process quit, or a second copy did: the real one runs on, so a fresh
            // report is asked for rather than the one it sent being dropped.
            send(ThawCommands.watchSpaces())
        }
    }

    func stop() {
        guard !observers.isEmpty else { return }
        observers.forEach { $0.0.removeObserver($0.1) }
        observers = []
        runningApplications?.stop()
        runningApplications = nil
        send(ThawCommands.unwatchSpaces())
    }

    /// The report as the conditions read it: each display's desktop numbers and the one it shows.
    static func reading(of report: ActiveSpaceReport) -> SpacesReading {
        SpacesReading(displays: report.displays.map {
            SpacesReading.Display(id: $0.id, name: $0.name, desktops: $0.desktops, currentDesktop: $0.currentDesktop)
        })
    }
}
