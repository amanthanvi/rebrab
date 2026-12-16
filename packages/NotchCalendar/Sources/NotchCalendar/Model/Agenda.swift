//
//  Agenda.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// What is happening at one moment: the meetings in progress, the next event and the room before it. Pure over the
/// events and the time, so each decision is tested without a calendar.
public struct AgendaMoment: Equatable, Sendable {
    /// Timed events that have started and not ended, the one that started latest first.
    public var current: [AgendaEvent]
    /// The first timed event that starts after the moment.
    public var next: AgendaEvent?
    /// How long there is before the next event: from the moment, or from when the current meetings end, whichever is
    /// later, until it starts. Nil without a next event. Zero when it is back to back, or overlaps.
    public var freeBeforeNext: TimeInterval?
    /// All-day events that cover the moment, which are listed apart from the timed ones.
    public var allDay: [AgendaEvent]

    public init(current: [AgendaEvent] = [], next: AgendaEvent? = nil, freeBeforeNext: TimeInterval? = nil, allDay: [AgendaEvent] = []) {
        self.current = current
        self.next = next
        self.freeBeforeNext = freeBeforeNext
        self.allDay = allDay
    }

    /// The meeting the current-meeting view is about: the latest one to have started.
    public var headline: AgendaEvent? {
        current.first
    }
}

public enum Agenda {
    /// What is happening at `moment`. Events are classified by `EventShape`: a multi-day or midnight-to-midnight event is
    /// all-day, and a zero-length one is next but never in progress.
    public static func moment(of events: [AgendaEvent], at moment: Date, calendar: Calendar = .current) -> AgendaMoment {
        let shaped = events.map { ($0, $0.shape(calendar: calendar)) }
        let timed = shaped.filter { $0.1 == .timed }.map(\.0)
        let upcoming = shaped.filter { $0.1 != .allDay }.map(\.0)
        let current = timed
            .filter { $0.start <= moment && moment < $0.end }
            .sorted { ($0.start, $0.id) > ($1.start, $1.id) }
        let next = upcoming
            .filter { $0.start > moment }
            .min { ($0.start, $0.id) < ($1.start, $1.id) }
        let free = next.map { upcoming -> TimeInterval in
            let busyUntil = current.map(\.end).max() ?? moment
            return max(upcoming.start.timeIntervalSince(max(busyUntil, moment)), 0)
        }
        let allDay = shaped.filter { $0.1 == .allDay && $0.0.start <= moment && moment < $0.0.end }.map(\.0)
            .sorted { ($0.start, $0.id) < ($1.start, $1.id) }
        return AgendaMoment(current: current, next: next, freeBeforeNext: free, allDay: allDay)
    }

    /// How far through a meeting the moment is, in 0...1.
    public static func progress(of event: AgendaEvent, at moment: Date) -> Double {
        guard event.duration > 0 else { return 0 }
        return min(max(moment.timeIntervalSince(event.start) / event.duration, 0), 1)
    }

    /// How long is left of a meeting at the moment, never below zero.
    public static func remaining(of event: AgendaEvent, at moment: Date) -> TimeInterval {
        max(event.end.timeIntervalSince(moment), 0)
    }

    /// The events to list for the tray, in this order: the all-day ones that cover `from`'s day so far, then the timed ones that
    /// end after `from` and start before `until`, then all-day ones that start later (tomorrow's), each in start order. A
    /// day-long event that began earlier doesn't push the meeting in progress down, and tomorrow's doesn't jump ahead of it.
    public static func listed(_ events: [AgendaEvent], from: Date, until: Date, calendar: Calendar = .current) -> [AgendaEvent] {
        func group(_ event: AgendaEvent) -> Int {
            switch event.shape(calendar: calendar) {
            case .allDay: event.start <= from ? 0 : 2
            case .timed, .instant: 1
            }
        }
        return events
            .filter { $0.end > from && $0.start < until || ($0.shape(calendar: calendar) == .instant && $0.start >= from && $0.start < until) }
            .sorted { (group($0), $0.start, $0.id) < (group($1), $1.start, $1.id) }
    }
}

/// The timeline scrub (NS-CAL-004): the moment the agenda is looked at, from 15 minutes back to 60 minutes ahead of
/// now, with stops at now, 15, 30, 45 and 60 minutes ahead and at 15 minutes back.
public enum AgendaScrub {
    /// The stops, in minutes from now.
    public static let stops: [Int] = [-15, 0, 15, 30, 45, 60]
    public static let range: ClosedRange<Int> = -15 ... 60

    /// The slider's position (0 for the first stop) for a stop in minutes, the "Now" stop for one that isn't a stop.
    public static func sliderIndex(forMinutes minutes: Int) -> Int {
        stops.firstIndex(of: minutes) ?? (stops.firstIndex(of: 0) ?? 0)
    }

    /// The stop in minutes for a slider position, which is clamped into the stops.
    public static func minutes(forSliderIndex index: Int) -> Int {
        stops[min(max(index, 0), stops.count - 1)]
    }

    /// The moment a stop stands for.
    public static func date(offsetMinutes: Int, now: Date) -> Date {
        now.addingTimeInterval(Double(min(max(offsetMinutes, range.lowerBound), range.upperBound)) * 60)
    }

    /// The span of events to read so the whole scrub range, and a day beyond it for the list, is covered.
    public static func fetchWindow(now: Date, hoursAhead: Int = 24) -> DateInterval {
        DateInterval(start: now.addingTimeInterval(Double(range.lowerBound) * 60), end: now.addingTimeInterval(Double(hoursAhead) * 3600))
    }
}

/// How a duration reads in the notch: "in 5 min", "1 h 5 min", "now".
public enum AgendaText {
    /// A short span: whole minutes, rounded up so "0 min" is never shown while there is still time.
    public static func span(_ interval: TimeInterval) -> String {
        let minutes = Int((max(interval, 0) / 60).rounded(.up))
        if minutes <= 0 { return String(localized: "now") }
        if minutes < 60 { return String(localized: "\(minutes) min") }
        let hours = minutes / 60
        let rest = minutes % 60
        if rest == 0 { return String(localized: "\(hours) h") }
        return String(localized: "\(hours) h \(rest) min")
    }

    /// A clock time, with the day in front when it isn't today: "9:00 AM", "Tomorrow 9:00 AM", "Thu 9:00 AM".
    public static func when(_ date: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let time = date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).hour().minute())
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        switch days {
        case 0: return time
        case 1: return String(localized: "Tomorrow \(time)", locale: locale)
        case -1: return String(localized: "Yesterday \(time)", locale: locale)
        default:
            let weekday = date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).weekday(.abbreviated))
            return String(localized: "\(weekday) \(time)", locale: locale)
        }
    }

    /// The label for an all-day event in the list: "All day" while it covers today, and the day it starts on (Tomorrow, or the
    /// weekday) when that is after today, so tomorrow's birthday doesn't read as today's.
    public static func allDayLabel(start: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: start)).day ?? 0
        switch days {
        case ...0: return String(localized: "All day", locale: locale)
        case 1: return String(localized: "Tomorrow", locale: locale)
        default: return start.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).weekday(.abbreviated))
        }
    }

    /// What the next event's gap says: whether there is time before it.
    public static func room(_ free: TimeInterval?) -> String? {
        guard let free else { return nil }
        if free < 60 { return String(localized: "No time before it") }
        return String(localized: "\(span(free)) free before it")
    }
}
