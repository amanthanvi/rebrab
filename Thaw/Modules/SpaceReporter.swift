//
//  SpaceReporter.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import MenuBarModel
import ThawModuleKit

/// Builds the report of desktops a module can read. This is the only place the Spaces reach a module: the private
/// window server calls stay in `Bridging`, and a module gets desktop numbers and display names, never a way to ask.
nonisolated enum ActiveSpaceReportBuilder {
    /// The identifier the window server gives the one display entry when displays don't have separate Spaces.
    static let sharedDisplayIdentifier = "Main"

    /// - Parameters:
    ///   - spaces: Every Space the window server lists, in Mission Control's order per display.
    ///   - shown: The Space each display shows now.
    ///   - displayNames: Display names keyed by display UUID.
    ///   - mainDisplayID: The UUID of the main screen. With displays sharing their Spaces the window server
    ///     says "Main" in place of it, so it is mapped back and a saved trigger keeps matching when the
    ///     setting is switched.
    static func make(
        spaces: [Bridging.ManagedSpace],
        shown: Set<CGSSpaceID>,
        displayNames: [String: String],
        mainDisplayID: String?
    ) -> ActiveSpaceReport {
        let numbers = SpaceLabels.desktopNumbers(spaces)
        var order: [String] = []
        var desktops: [String: [Int]] = [:]
        var current: [String: Int] = [:]
        for space in spaces {
            let id = space.displayIdentifier == sharedDisplayIdentifier ? (mainDisplayID ?? space.displayIdentifier) : space.displayIdentifier
            if desktops[id] == nil {
                order.append(id)
                desktops[id] = []
            }
            guard let number = numbers[space.spaceID] else { continue }
            desktops[id]?.append(number)
            if shown.contains(space.spaceID) {
                current[id] = number
            }
        }
        let fallback = String(localized: "Display", comment: "A display whose name Rebrab doesn't know.")
        return ActiveSpaceReport(displays: order.map { id in
            .init(id: id, name: displayNames[id] ?? fallback, desktops: desktops[id] ?? [], currentDesktop: current[id])
        })
    }
}

/// Tells the Triggers module which desktop each display shows. A module asks with `rebrab://watch-spaces`, which
/// Rebrab checks like its other requests, and is answered at once; after that each Space switch, and each Space made
/// or removed, posts a new report until the module sends `rebrab://unwatch-spaces` or quits. Nothing polls, and
/// nothing is posted while no module is watching.
@MainActor
final class SpaceReporter {
    static let shared = SpaceReporter()

    /// The report as the window server gives it now. It reads the Space list and each display's shown Space, and
    /// no window list, so it is cheap on the main thread.
    static func liveReport() -> ActiveSpaceReport {
        var names: [String: String] = [:]
        for screen in NSScreen.screens {
            if let uuid = Bridging.getDisplayUUIDString(for: screen.displayID) {
                names[uuid] = screen.localizedName
            }
        }
        let main = NSScreen.screens.first.flatMap { Bridging.getDisplayUUIDString(for: $0.displayID) }
        return ActiveSpaceReportBuilder.make(
            spaces: Bridging.getManagedSpaces(),
            shown: SpaceChanges.liveShownSpaceIDs(),
            displayNames: names,
            mainDisplayID: main
        )
    }

    /// Posts the report. Under unit tests it posts nothing, so a running Triggers module isn't answered by a
    /// test; tests replace it to see what would be sent.
    static func liveDeliver(_ name: Notification.Name, _ userInfo: [String: String]) {
        guard !TestHosting.isActive(environment: ProcessInfo.processInfo.environment) else { return }
        DistributedNotificationCenter.default().postNotificationName(name, object: nil, userInfo: userInfo, deliverImmediately: true)
    }

    private let hostBundleIdentifier: String?
    private let snapshot: () -> ActiveSpaceReport
    private let deliver: (Notification.Name, [String: String]) -> Void
    /// The approved senders that asked for the report and haven't let go.
    private(set) var watchers: Set<String> = []
    private var tasks: [Task<Void, Never>] = []

    init(
        hostBundleIdentifier: String? = Bundle.main.bundleIdentifier,
        snapshot: @escaping () -> ActiveSpaceReport = { SpaceReporter.liveReport() },
        deliver: @escaping (Notification.Name, [String: String]) -> Void = { SpaceReporter.liveDeliver($0, $1) }
    ) {
        self.hostBundleIdentifier = hostBundleIdentifier
        self.snapshot = snapshot
        self.deliver = deliver
    }

    /// Whether the reporter follows Space changes. It is started with the modules, before any is launched.
    var isListening: Bool {
        !tasks.isEmpty
    }

    /// Reports Space changes to the senders that are watching. A request that arrives before this is answered
    /// at once and its sender is remembered, so the order of the two doesn't matter.
    func start(changes: SpaceChanges) {
        guard !isListening else { return }
        // A switch settles quickly; a Space made or removed is read after the window server has published it.
        tasks = [
            changes.activeSpaceTask(debounce: .milliseconds(100)) { [weak self] _ in self?.spacesChanged() },
            changes.spaceListTask(debounce: SpaceDirectory.settleDelay) { [weak self] in self?.spacesChanged() },
        ]
    }

    func stop() {
        tasks.forEach { $0.cancel() }
        tasks = []
        watchers = []
    }

    /// An approved sender asked for the report, which also says it is listening: it gets the report now.
    func watch(sender: String) {
        watchers.insert(sender)
        send()
    }

    func unwatch(sender: String) {
        watchers.remove(sender)
    }

    /// A module quit, so it no longer watches.
    func moduleQuit(bundleIdentifier: String) {
        watchers.remove(bundleIdentifier)
    }

    /// Privacy withdrew these senders' approval (#416): they no longer watch. The reporter keeps listening, so a later
    /// watch works and any sender still watching keeps getting the shared report.
    func withdraw(senders withdrawn: Set<String>) {
        watchers.subtract(withdrawn)
    }

    func spacesChanged() {
        guard !watchers.isEmpty else { return }
        send()
    }

    private func send() {
        guard let host = hostBundleIdentifier else { return }
        deliver(ActiveSpaceReport.reportNotificationName(hostBundleIdentifier: host), snapshot().userInfo)
    }
}
