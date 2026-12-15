//
//  TriggerLog.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// One thing the engine did or was asked to try. It holds a trigger's identity and what happened, never a
/// network name, a place, a device or script output: the window looks the trigger's title up when it shows the line.
public struct TriggerEvent: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case started
        case stopped
        /// What the trigger showed was let go after its reveal time ran out.
        case holdEnded
        /// A test run said this about the trigger's condition.
        case testRun(Truth)
        case allOff
        case allOn
    }

    public var id: UUID
    public var date: Date
    public var triggerID: UUID?
    public var kind: Kind

    public init(id: UUID = UUID(), date: Date, triggerID: UUID? = nil, kind: Kind) {
        self.id = id
        self.date = date
        self.triggerID = triggerID
        self.kind = kind
    }
}

/// The last few events, newest first, kept in memory only: nothing is written to disk or to the system log.
public struct TriggerLog: Equatable, Sendable {
    public static let limit = 50

    public private(set) var events: [TriggerEvent] = []

    public init() {}

    public mutating func append(_ event: TriggerEvent) {
        events.insert(event, at: 0)
        if events.count > Self.limit {
            events.removeLast(events.count - Self.limit)
        }
    }

    public mutating func clear() {
        events = []
    }
}

extension TriggerEvent {
    /// What happened, in words, without naming the trigger.
    public var summary: String {
        switch kind {
        case .started: String(localized: "Started")
        case .stopped: String(localized: "Stopped")
        case .holdEnded: String(localized: "Let go of what it showed")
        case .testRun(.yes): String(localized: "Test run: the condition holds")
        case .testRun(.no): String(localized: "Test run: the condition does not hold")
        case .testRun(.unknown): String(localized: "Test run: can't tell yet")
        case .allOff: String(localized: "All triggers switched off")
        case .allOn: String(localized: "All triggers switched on")
        }
    }
}
