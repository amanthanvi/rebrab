//
//  TriggerTestRun.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// What a trigger would do if the Mac stayed as it is now. It reads the same readings the engine reads
/// and touches nothing: no item is shown, no profile switched.
public struct TriggerTestRun: Equatable, Sendable {
    public struct Part: Equatable, Sendable {
        public var condition: Condition
        public var truth: Truth
    }

    /// Each condition on its own, in the order they are listed.
    public var parts: [Part]
    /// All of them together, by the trigger's own all-of or any-of.
    public var overall: Truth
    /// Permissions the trigger needs that are not allowed yet.
    public var missingPermissions: [TriggerPermission]
    /// Seconds the condition would have to keep holding before the trigger acts.
    public var delaySeconds: Double
    public var actions: [TriggerAction]
    public var revealDuration: RevealDuration
}

extension Trigger {
    public func testRun(in environment: TriggerEnvironment) -> TriggerTestRun {
        let conditions: [Condition]
        switch condition {
        case let .all(parts), let .any(parts): conditions = parts
        default: conditions = [condition]
        }
        return TriggerTestRun(
            parts: conditions.map { .init(condition: $0, truth: $0.evaluate(in: environment)) },
            overall: condition.evaluate(in: environment),
            missingPermissions: requiredPermissions.filter { !environment.permission($0).isGranted }.sorted { $0.rawValue < $1.rawValue },
            delaySeconds: delaySeconds,
            actions: actions,
            revealDuration: revealDuration
        )
    }
}

extension TriggerTestRun {
    /// One sentence on the outcome, such as "It would act now: show the hidden section."
    public var outcome: String {
        let doing = actions.map(\.summary).formatted(.list(type: .and))
        switch overall {
        case .yes:
            if !missingPermissions.isEmpty {
                return String(localized: "The condition holds, but the trigger waits until the permission it needs is allowed.")
            }
            if delaySeconds > 0 {
                return String(localized: "The condition holds. After \(Int(delaySeconds)) seconds it would: \(doing).")
            }
            return String(localized: "The condition holds. It would: \(doing).")
        case .no: return String(localized: "The condition does not hold, so the trigger would do nothing now.")
        case .unknown: return String(localized: "Rebrab can't tell yet, so the trigger would do nothing until it can.")
        }
    }
}

extension RevealDuration {
    public var summary: String {
        switch self {
        case .untilClears: String(localized: "Until the condition clears")
        case let .forTime(seconds): String(localized: "For \(Int(seconds)) seconds")
        case .forever: String(localized: "Until the trigger is switched off")
        }
    }
}
