//
//  EventShapeTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import NotchCalendar
import Testing

/// A calendar in a fixed zone, so midnight is the same on every Mac the tests run on.
private let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
    return calendar
}()

private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    utc.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute)) ?? .distantPast
}

private func event(_ id: String, from start: Date, to end: Date, allDay: Bool = false) -> AgendaEvent {
    AgendaEvent(id: id, calendarID: "c", title: id, start: start, end: end, isAllDay: allDay)
}

@Suite("Events that are all-day in all but name, and events with no length")
struct EventShapeTests {
    private let now = date(25, 10)

    @Test("A timed event of an ordinary length is timed")
    func ordinary() {
        #expect(event("a", from: date(25, 9), to: date(25, 10)).shape(calendar: utc) == .timed)
        #expect(event("b", from: date(25, 23), to: date(26, 1)).shape(calendar: utc) == .timed, "across midnight but short")
        #expect(event("c", from: date(25, 0, 30), to: date(25, 23, 30)).shape(calendar: utc) == .timed, "long, but not midnight to midnight, and under a day")
    }

    @Test("A hotel stay and a conference that run for days are all-day, however they are flagged")
    func multiDay() {
        let stay = event("stay", from: date(24, 15), to: date(27, 11))
        let conference = event("conf", from: date(24, 9), to: date(26, 17))
        #expect(stay.shape(calendar: utc) == .allDay)
        #expect(conference.shape(calendar: utc) == .allDay)
        #expect(event("exactly", from: date(25, 9), to: date(26, 9)).shape(calendar: utc) == .allDay, "24 hours")
        let moment = Agenda.moment(of: [stay, conference], at: now, calendar: utc)
        #expect(moment.current.isEmpty, "not a meeting in progress")
        #expect(moment.next == nil)
        #expect(moment.allDay.map(\.id) == ["conf", "stay"], "listed as all-day")
    }

    @Test("A midnight-to-midnight import, flagged timed, is all-day")
    func midnightToMidnight() {
        #expect(event("a", from: date(25, 0), to: date(26, 0)).shape(calendar: utc) == .allDay)
        #expect(event("b", from: date(25, 0), to: date(25, 23, 59)).shape(calendar: utc) == .allDay, "ending a minute before midnight")
        #expect(event("c", from: date(25, 0), to: date(25, 12)).shape(calendar: utc) == .timed, "from midnight but not to it")
        #expect(MeetingWarning.begins(for: event("a", from: date(25, 0), to: date(26, 0)), lead: 5, calendar: utc) == nil, "never warned")
    }

    @Test("A flagged all-day event is all-day")
    func flagged() {
        #expect(event("a", from: date(25, 0), to: date(26, 0), allDay: true).shape(calendar: utc) == .allDay)
    }

    @Test("A zero-length event is next and is warned about, but is never in progress")
    func instant() {
        let reminder = event("r", from: date(25, 11), to: date(25, 11))
        #expect(reminder.shape(calendar: utc) == .instant)
        let before = Agenda.moment(of: [reminder], at: now, calendar: utc)
        #expect(before.next?.id == "r")
        #expect(before.current.isEmpty)
        #expect(Agenda.moment(of: [reminder], at: date(25, 11), calendar: utc).current.isEmpty, "never in progress")
        #expect(MeetingWarning.begins(for: reminder, lead: 5, calendar: utc) == date(25, 10, 55))
        #expect(MeetingWarning.due(events: [reminder], now: date(25, 10, 56), lead: 5, warned: [], calendar: utc)?.id == "r")
        // Its start is a boundary, its (same) end isn't a second one, and a past one is none.
        #expect(MeetingWarning.nextBoundary(events: [reminder], now: now, lead: 5, warns: false, calendar: utc) == date(25, 11))
        #expect(MeetingWarning.nextBoundary(events: [reminder], now: date(25, 12), lead: 5, warns: true, calendar: utc) == nil)
    }

    @Test("A multi-day event never moves the boundary timer or the banner")
    func boundary() {
        let stay = event("stay", from: date(24, 15), to: date(27, 11))
        #expect(MeetingWarning.nextBoundary(events: [stay], now: now, lead: 5, warns: true, calendar: utc) == nil)
        #expect(MeetingWarning.due(events: [event("stay2", from: date(25, 10, 2), to: date(28, 10))], now: now, lead: 5, warned: [], calendar: utc) == nil)
    }

    @Test("The list puts today's all-day events first, then the meetings, and tomorrow's all-day events after them")
    func listing() {
        let today = event("today", from: date(25, 0), to: date(26, 0), allDay: true)
        let tomorrow = event("tomorrow", from: date(26, 0), to: date(27, 0), allDay: true)
        let meeting = event("meeting", from: date(25, 9), to: date(25, 11))
        let later = event("later", from: date(25, 14), to: date(25, 15))
        let stay = event("stay", from: date(24, 15), to: date(27, 11))
        let listed = Agenda.listed([tomorrow, later, meeting, stay, today], from: date(25, 9, 45), until: date(26, 10), calendar: utc)
        #expect(listed.map(\.id) == ["stay", "today", "meeting", "later", "tomorrow"])
    }
}

@Suite("How the notch words a time, and how the scrub's slider maps to its stops")
struct AgendaWordingTests {
    private let en = Locale(identifier: "en_US")

    @Test("A time today is just the time; another day names the day")
    func when() {
        let now = date(25, 10)
        #expect(AgendaText.when(date(25, 15), now: now, calendar: utc, locale: en).hasPrefix("3:00"))
        #expect(AgendaText.when(date(26, 9), now: now, calendar: utc, locale: en).hasPrefix("Tomorrow"))
        #expect(AgendaText.when(date(24, 9), now: now, calendar: utc, locale: en).hasPrefix("Yesterday"))
        #expect(AgendaText.when(date(28, 9), now: now, calendar: utc, locale: en).hasPrefix("Sat"))
    }

    @Test("An all-day event is \"All day\" while it covers today, and names its day when it starts later")
    func allDayLabel() {
        let now = date(25, 10)
        #expect(AgendaText.allDayLabel(start: date(25, 0), now: now, calendar: utc, locale: en) == "All day")
        #expect(AgendaText.allDayLabel(start: date(24, 0), now: now, calendar: utc, locale: en) == "All day", "began yesterday, still on")
        #expect(AgendaText.allDayLabel(start: date(26, 0), now: now, calendar: utc, locale: en) == "Tomorrow")
        #expect(AgendaText.allDayLabel(start: date(28, 0), now: now, calendar: utc, locale: en) == "Sat")
    }

    @Test("The slider's positions are the stops, and anything else is Now")
    func slider() {
        #expect(AgendaScrub.stops.indices.map { AgendaScrub.minutes(forSliderIndex: $0) } == AgendaScrub.stops)
        #expect(AgendaScrub.stops.map { AgendaScrub.sliderIndex(forMinutes: $0) } == Array(AgendaScrub.stops.indices))
        #expect(AgendaScrub.minutes(forSliderIndex: -3) == -15)
        #expect(AgendaScrub.minutes(forSliderIndex: 99) == 60)
        #expect(AgendaScrub.sliderIndex(forMinutes: 7) == AgendaScrub.sliderIndex(forMinutes: 0), "not a stop: Now")
    }
}

/// A calendar in a zone with clock changes, and a way to build moments in it.
private func zoned(_ identifier: String) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: identifier) ?? .gmt
    return calendar
}

private func moment(_ calendar: Calendar, _ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)) ?? .distantPast
}

@Suite("A day is a calendar day, however many hours a clock change makes it")
struct EventShapeClockChangeTests {
    @Test("New York, spring forward (2026-03-08, a 23-hour day): a full day of wall time is all-day though 23 hours elapse")
    func springForward() {
        let ny = zoned("America/New_York")
        // From 09:00 on the 7th to 09:00 on the 8th, across the change at 02:00.
        let start = moment(ny, 2026, 3, 7, 9)
        let end = moment(ny, 2026, 3, 8, 9)
        #expect(end.timeIntervalSince(start) == 23 * 3600)
        #expect(AgendaEvent(id: "a", calendarID: "c", title: "a", start: start, end: end).shape(calendar: ny) == .allDay)
        // Midnight to midnight on that day is one 23-hour day, all-day, and the next 24-hour one is too.
        let dayStart = moment(ny, 2026, 3, 8, 0)
        let nextStart = moment(ny, 2026, 3, 9, 0)
        #expect(nextStart.timeIntervalSince(dayStart) == 23 * 3600)
        #expect(AgendaEvent(id: "b", calendarID: "c", title: "b", start: dayStart, end: nextStart).shape(calendar: ny) == .allDay)
        // A meeting that crosses the change is still a meeting.
        #expect(AgendaEvent(id: "c", calendarID: "c", title: "c", start: moment(ny, 2026, 3, 8, 1), end: moment(ny, 2026, 3, 8, 4)).shape(calendar: ny) == .timed)
    }

    @Test("New York, fall back (2026-11-01, a 25-hour day): 24 hours elapsed is less than a day, so it is a meeting")
    func fallBack() {
        let ny = zoned("America/New_York")
        // From 00:30 to 23:30 on the day, across the change at 02:00: 23 hours on the wall clock, 24 elapsed.
        let start = moment(ny, 2026, 11, 1, 0, 30)
        let end = moment(ny, 2026, 11, 1, 23, 30)
        #expect(end.timeIntervalSince(start) == 24 * 3600)
        #expect(AgendaEvent(id: "a", calendarID: "c", title: "a", start: start, end: end).shape(calendar: ny) == .timed)
        #expect(AgendaEvent(id: "b", calendarID: "c", title: "b", start: moment(ny, 2026, 11, 1, 9), end: moment(ny, 2026, 11, 2, 9)).shape(calendar: ny) == .allDay)
        // Midnight to midnight across the 25-hour day.
        #expect(AgendaEvent(id: "c", calendarID: "c", title: "c", start: moment(ny, 2026, 11, 1, 0), end: moment(ny, 2026, 11, 2, 0)).shape(calendar: ny) == .allDay)
    }

    @Test("Santiago, where the clock changes at midnight and a day can start at 01:00: that day's first moment is its midnight")
    func santiago() {
        let santiago = zoned("America/Santiago")
        // 2026-09-06: the clocks go forward at 24:00 on Saturday, so Sunday starts at 01:00.
        let dayStart = santiago.dateInterval(of: .day, for: moment(santiago, 2026, 9, 6, 12))?.start ?? .distantPast
        let nextStart = santiago.dateInterval(of: .day, for: moment(santiago, 2026, 9, 7, 12))?.start ?? .distantPast
        let components = santiago.dateComponents([.hour], from: dayStart)
        #expect(components.hour == 1, "the day starts at 01:00 here")
        #expect(AgendaEvent(id: "a", calendarID: "c", title: "a", start: dayStart, end: nextStart).shape(calendar: santiago) == .allDay)
        // And one that ends a minute before the day does.
        #expect(AgendaEvent(id: "b", calendarID: "c", title: "b", start: dayStart, end: nextStart.addingTimeInterval(-60)).shape(calendar: santiago) == .allDay)
        #expect(AgendaEvent(id: "c", calendarID: "c", title: "c", start: dayStart, end: nextStart.addingTimeInterval(-3600)).shape(calendar: santiago) == .timed)
    }
}
