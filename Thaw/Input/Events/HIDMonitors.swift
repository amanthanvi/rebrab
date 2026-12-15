//
//  HIDMonitors.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation

/// The NSEvent monitors HIDEventManager runs. Each one runs only while something needs it (PERF-009): the press,
/// release and drag monitors while the manager is enabled, the scroll monitor only while Show on scroll is on too.
///
/// The drag monitor stays on with the manager: an item drag's start is core, with no setting, and a drag event sent
/// before a monitor is installed never reaches it, so arming it per press would miss quick ⌘-drags.
nonisolated enum HIDMonitor: CaseIterable, Sendable {
    case mouseDown
    case mouseUp
    case rightMouseUp
    case mouseDragged
    case scrollWheel

    /// The events each monitor receives. The live monitors are built from this table.
    var eventMask: NSEvent.EventTypeMask {
        switch self {
        case .mouseDown: [.leftMouseDown, .rightMouseDown]
        case .mouseUp: .leftMouseUp
        case .rightMouseUp: .rightMouseUp
        case .mouseDragged: .leftMouseDragged
        case .scrollWheel: .scrollWheel
        }
    }

    /// The monitors to run: none while the manager is disabled; otherwise the press, release and drag monitors, and
    /// the scroll monitor only while Show on scroll is on.
    static func wantedMonitors(isEnabled: Bool, showOnScroll: Bool) -> Set<Self> {
        guard isEnabled else {
            return []
        }
        var wanted: Set<Self> = [.mouseDown, .mouseUp, .rightMouseUp, .mouseDragged]
        if showOnScroll {
            wanted.insert(.scrollWheel)
        }
        return wanted
    }
}

/// Owns HIDEventManager's NSEvent monitors and brings them in line with the set it wants.
///
/// A monitor's running state is read from the monitor itself, so one whose start failed is started again by the next
/// synchronize, and none is installed twice.
@MainActor
final class HIDMonitorSet {
    /// Gets one event and returns it, or another, to pass on; a local monitor honours the return.
    typealias Handler = (NSEvent) -> NSEvent?
    /// Builds the monitor for a kind around its handler, without starting it. Tests pass fakes that keep the handler.
    typealias Factory = @MainActor (HIDMonitor, @escaping Handler) -> any EventMonitorProtocol

    /// What asked for a synchronize, for the DEBUG log.
    enum Cause: String {
        case enable
        case disable
        case setting
        case healthCheck = "health check"
    }

    private let monitors: [HIDMonitor: any EventMonitorProtocol]

    /// The task that follows Show on scroll; replaced by each observe(_:onChange:).
    private var observationTask: Task<Void, Never>?

    /// Builds every monitor at once; none starts until the first synchronize.
    init(factory: Factory, handler: (HIDMonitor) -> Handler) {
        var monitors = [HIDMonitor: any EventMonitorProtocol]()
        for kind in HIDMonitor.allCases {
            monitors[kind] = factory(kind, handler(kind))
        }
        self.monitors = monitors
    }

    isolated deinit {
        observationTask?.cancel()
    }

    /// Whether the monitor for a kind is installed now.
    func isRunning(_ kind: HIDMonitor) -> Bool {
        monitors[kind]?.isRunning ?? false
    }

    /// Starts each wanted monitor that isn't running and stops each running one that isn't wanted.
    func synchronize(wanted: Set<HIDMonitor>, cause: Cause) {
        for kind in HIDMonitor.allCases {
            guard let monitor = monitors[kind] else {
                continue
            }
            let isWanted = wanted.contains(kind)
            guard isWanted != monitor.isRunning else {
                continue
            }
            if isWanted {
                monitor.start()
            } else {
                monitor.stop()
            }
            #if DEBUG
                HIDEventManager.diagLog.debug(
                    "monitors: \(isWanted ? "started" : "stopped") \(String(describing: kind)) (\(cause.rawValue)), running \(monitor.isRunning)"
                )
            #endif
        }
    }

    /// Calls onChange whenever Show on scroll changes, replacing any earlier observation. read returns nil once its
    /// owner has gone, which ends the observation.
    func observe(showOnScroll read: @escaping @MainActor @Sendable () -> Bool?, onChange: @escaping @MainActor @Sendable () -> Void) {
        observationTask?.cancel()
        observationTask = Task { @MainActor in
            for await value in Observations({ read() }) {
                guard value != nil, !Task.isCancelled else {
                    return
                }
                onChange()
            }
        }
    }
}
