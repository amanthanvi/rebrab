//
//  EventShape.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// How an event is treated, whatever its all-day flag says. Calendars hold events that are all-day in all but name: a hotel
/// stay or a conference that runs for days, an import that runs from midnight to midnight, and others that start and end at the
/// same instant. This one pure helper decides, so the current meeting, "Next", the banner, the list and the boundary timer
/// all agree.
public enum EventShape: Equatable, Sendable {
    /// A meeting with a start and an end: it can be in progress, next, warned about and joined.
    case timed
    /// All day, or long enough that it is not a meeting to go to: it covers days rather than an hour of them. It is listed
    /// apart, and is never the meeting in progress, the next event or a banner.
    case allDay
    /// Starts and ends at one instant (a reminder-like event): it is next, and is warned about, but is never in progress.
    case instant

    /// An event this long or longer is a span of days.
    public static let allDayLength: TimeInterval = 24 * 3600
    /// A midnight-to-midnight event may end this long before the midnight (a "23:59" end).
    static let midnightSlack: TimeInterval = 60

    public static func of(_ event: AgendaEvent, calendar: Calendar = .current) -> EventShape {
        if event.isAllDay { return .allDay }
        if event.end <= event.start { return event.end == event.start ? .instant : .allDay }
        if spansADay(event, calendar: calendar) { return .allDay }
        if startsAtMidnight(event.start, calendar: calendar), endsAtMidnight(event.end, calendar: calendar) { return .allDay }
        return .timed
    }

    /// Whether the event runs for a calendar day or more: its end is no earlier than the same time on the next day. Counted in
    /// calendar days, not seconds, so a day of 23 or 25 hours (a clock change) is still a day.
    private static func spansADay(_ event: AgendaEvent, calendar: Calendar) -> Bool {
        guard let nextDay = calendar.date(byAdding: .day, value: 1, to: event.start) else { return event.duration >= allDayLength }
        return event.end >= nextDay
    }

    /// The first moment of a day, which is not midnight in every zone and on every day.
    private static func startsAtMidnight(_ date: Date, calendar: Calendar) -> Bool {
        calendar.dateInterval(of: .day, for: date)?.start == date
    }

    /// At the start of a day, or within a minute before the end of one.
    private static func endsAtMidnight(_ date: Date, calendar: Calendar) -> Bool {
        guard let day = calendar.dateInterval(of: .day, for: date) else { return false }
        return day.start == date || (day.end.timeIntervalSince(date) >= 0 && day.end.timeIntervalSince(date) <= midnightSlack)
    }
}

extension AgendaEvent {
    /// How the agenda treats this event.
    public func shape(calendar: Calendar = .current) -> EventShape {
        EventShape.of(self, calendar: calendar)
    }
}
