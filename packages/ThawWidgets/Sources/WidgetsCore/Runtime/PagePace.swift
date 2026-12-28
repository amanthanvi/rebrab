//
//  PagePace.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// When a Web page step asks next.
///
/// Regular reads keep the beat they would have without retries: one interval after the last regular one ended. A request
/// that got no answer is followed by a retry after 30 seconds, then 60, 120 and so on until the page answers, but only in
/// between: a retry that would leave the next regular read less than 30 seconds isn't made. So no outage shows for longer
/// than without retries, and a page that stays unreachable is soon asked only at its interval.
///
/// It outlives the step being dropped, so that the switch or the widget going off and on, the items hiding and showing, or
/// a new address doesn't bring a second request within the 30 seconds docs/NETWORK.md promises.
struct PagePace {
    private static let floor = URLRequestSettings.minimumInterval
    /// How late a retry may be made and still count as leaving the floor. The engine's timer is up to 0.1 s late by design,
    /// or 0.5 s when it is set for a sampled source: a retry made later than this, with no room to spare, is skipped.
    private static let slack = 0.25

    /// What the last request asked for, and when it started.
    private(set) var target = ""
    private var asked = Date.distantPast
    /// What the step showed when it was dropped, to show again while it waits.
    var value: FlowValue?
    /// When the next regular read is due. A step that was dropped is due at once.
    private var regular = Date.distantPast
    private var ended = Date.distantPast
    /// How many requests in a row got no answer.
    private var failures = 0

    /// When the step may ask next, seen from now: a retry that is overdue, as after a sleep, would be made now.
    func due(at now: Date) -> Date {
        let retry = max(ended.addingTimeInterval(Self.floor * pow(2, Double(failures - 1))), now)
        let hasRoom = regular.timeIntervalSince(retry) >= Self.floor - Self.slack
        return max(failures > 0 && hasRoom ? retry : regular, asked.addingTimeInterval(Self.floor))
    }

    /// Whether a step that would ask now has to wait. A last request ahead of now means the clock was set back.
    func holds(at now: Date) -> Bool {
        asked <= now && now < due(at: now)
    }

    /// A request starts.
    mutating func ask(_ target: String, now: Date) {
        self.target = target
        asked = now
        value = nil
    }

    /// The request ended. Returns when the next one is due.
    mutating func end(at date: Date, answered: Bool, every interval: Double) -> Date {
        ended = date
        failures = answered ? 0 : failures + 1
        if asked >= regular { regular = date.addingTimeInterval(interval) }
        return due(at: date)
    }

    /// The interval was edited by so many seconds. Returns when the next request is due.
    mutating func move(by seconds: Double) -> Date {
        regular = regular.addingTimeInterval(seconds)
        return due(at: ended)
    }

    /// The step was dropped, which can happen twice in a row: the second time it shows nothing any more.
    mutating func drop(showing shown: FlowValue?) {
        value = shown ?? value
        regular = .distantPast
        failures = 0
    }
}
