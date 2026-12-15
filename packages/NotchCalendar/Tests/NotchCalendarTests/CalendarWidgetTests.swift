//
//  CalendarWidgetTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import NotchCalendar
import Testing

@Suite("The calendar tray widget")
struct CalendarWidgetTests {
    @Test("When an event runs: until its end while on, its start later today, else its day")
    func when() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let time = Date.FormatStyle(date: .omitted, time: .shortened)
        let now = makeEvent("now", -10, 20)
        #expect(CalendarWidget.when(now, isNow: true, now: t0, calendar: calendar) == "Now, until \(now.end.formatted(time))")
        let later = makeEvent("later", 30, 60)
        #expect(CalendarWidget.when(later, isNow: false, now: t0, calendar: calendar) == "At \(later.start.formatted(time))")
        let tomorrow = makeEvent("tomorrow", 26 * 60, 27 * 60)
        #expect(!CalendarWidget.when(tomorrow, isNow: false, now: t0, calendar: calendar).hasPrefix("At "), "another day says its day")
    }
}
