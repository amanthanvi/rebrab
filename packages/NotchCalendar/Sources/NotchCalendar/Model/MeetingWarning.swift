//
//  MeetingWarning.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// When the warning banner shows (NS-CAL-009, 012): a set number of minutes before a timed event starts, until it starts.
/// Pure, so each decision is tested without a clock.
public enum MeetingWarning {
    /// The choices for how long before an event the warning shows.
    public static let leadChoices: [Int] = [1, 2, 3, 5, 10, 15, 30]
    public static let defaultLead = 5

    /// A lead that is one of the choices, the default for anything else.
    public static func validLead(_ minutes: Int) -> Int {
        leadChoices.contains(minutes) ? minutes : defaultLead
    }

    /// When the warning for an event begins. Nil for an all-day event (all-day by `EventShape`: a stay, a conference, a
    /// midnight-to-midnight import), which has no start to be early for. A zero-length event is warned about like any other.
    public static func begins(for event: AgendaEvent, lead: Int, calendar: Calendar = .current) -> Date? {
        guard event.shape(calendar: calendar) != .allDay else { return nil }
        return event.start.addingTimeInterval(-Double(validLead(lead)) * 60)
    }

    /// The event to warn about at `now`: one whose warning has begun and which hasn't started, that wasn't warned about
    /// already. The one that starts first when several are due.
    public static func due(events: [AgendaEvent], now: Date, lead: Int, warned: Set<String>, calendar: Calendar = .current) -> AgendaEvent? {
        events
            .filter { event in
                guard let begins = begins(for: event, lead: lead, calendar: calendar) else { return false }
                return begins <= now && now < event.start && !warned.contains(event.id)
            }
            .min { ($0.start, $0.id) < ($1.start, $1.id) }
    }

    /// The next moment anything changes for the agenda: a meeting starting or ending, or a warning beginning. The one
    /// timer the module sets sleeps until it. Nil when nothing is ahead.
    public static func nextBoundary(events: [AgendaEvent], now: Date, lead: Int, warns: Bool, calendar: Calendar = .current) -> Date? {
        var dates: [Date] = []
        for event in events {
            let shape = event.shape(calendar: calendar)
            guard shape != .allDay else { continue }
            dates.append(event.start)
            if shape == .timed { dates.append(event.end) }
            if warns, let begins = begins(for: event, lead: lead, calendar: calendar) { dates.append(begins) }
        }
        return dates.filter { $0 > now }.min()
    }
}
