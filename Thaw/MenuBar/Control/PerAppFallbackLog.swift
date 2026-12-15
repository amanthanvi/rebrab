//
//  PerAppFallbackLog.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import MenuBarControl
import MenuBarModel

/// #274: says in the log when Per-app hiding is chosen but can't run for want of the Control Center grant, once per change.
///
/// Two places stop it, and each keeps its own log:
/// - **A start** (`NativeAppHidingExperiment.enable`): at launch, the grant isn't asked for, so the mode stays Standard
///   while Per-app stays chosen.
/// - **A pass** (`MenuBarMechanism.applyPerApp`): in Per-app mode, a grant that has lapsed or gone stops every pass,
///   so nothing is hidden.
///
/// The line names the reason's category only: never a path, the grant's bookmark or the text macOS gave with it.
struct PerAppFallbackLog {
    /// Why the grant can't be used, as the log names it.
    enum Reason: String, Equatable, Sendable {
        case noGrant = "no Control Center app-list grant"
        case grantLapsed = "the Control Center app-list grant no longer works"
        case notThroughGrant = "Control Center's app list is readable, but not through a grant"
    }

    /// Where Per-app was stopped.
    enum Point: String, Sendable {
        case start = "its start"
        case pass = "a hiding pass"
    }

    let point: Point
    /// The reason last logged, or nil while Per-app can run.
    private(set) var last: Reason?
    /// Where a line goes. Tests replace it.
    var sink: (String) -> Void = { DiagLog(category: "PerAppFallback").warning("\($0)") }

    init(point: Point) {
        self.point = point
    }

    /// The reason for a grant state that stops Per-app, or nil when the grant can be used.
    static func reason(for state: GrantState) -> Reason? {
        switch state {
        case .fullDiskAccess, .bookmark: nil
        case .missing: .noGrant
        case .needsRegrant: .grantLapsed
        case .readableWithoutGrant: .notThroughGrant
        }
    }

    /// Notes the grant state at this point, and logs only when the reason changes: a fallback, a different reason, or Per-app
    /// able to run again.
    mutating func note(_ state: GrantState) {
        let reason = Self.reason(for: state)
        guard reason != last else { return }
        last = reason
        if let reason {
            sink("Per-app hiding is chosen but can't run (stopped at \(point.rawValue)): \(reason.rawValue).")
        } else {
            sink("Per-app hiding can run again at \(point.rawValue): the Control Center app-list grant works.")
        }
    }
}
