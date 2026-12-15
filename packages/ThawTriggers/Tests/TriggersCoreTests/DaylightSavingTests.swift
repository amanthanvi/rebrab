//
//  DaylightSavingTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import TriggersCore

@Suite("Schedules across daylight saving changes")
struct DaylightSavingTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }()

    private func at(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        Self.calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    private func environment(_ now: Date) -> TriggerEnvironment {
        TriggerEnvironment(now: now, calendar: Self.calendar)
    }

    private func next(_ schedule: ScheduleCondition, after now: Date) -> Date? {
        Condition.schedule(schedule).nextClockChange(after: now, calendar: Self.calendar)
    }

    @Test("When the clocks go forward, a boundary in the missing hour falls on the first moment after it")
    func springForward() {
        // 2026-03-08: 02:00 EST becomes 03:00 EDT.
        let window = ScheduleCondition(startMinute: 150, endMinute: 240)
        #expect(next(window, after: at(3, 8, 0, 30)) == at(3, 8, 3, 0))
        #expect(next(window, after: at(3, 8, 3, 0)) == at(3, 8, 4, 0))
        #expect(Condition.schedule(window).evaluate(in: environment(at(3, 8, 3, 0))) == .yes)
        #expect(Condition.schedule(window).evaluate(in: environment(at(3, 8, 4, 0))) == .no)
        #expect(next(window, after: at(3, 8, 4, 0)) == at(3, 9, 2, 30), "The next day is an ordinary one")
    }

    @Test("When the clocks go back, a window is the same on the wall in both passes through the repeated hour")
    func fallBack() {
        // 2026-11-01: 02:00 EDT becomes 01:00 EST, so 01:00 to 02:00 happens twice.
        let window = ScheduleCondition(startMinute: 90, endMinute: 150)
        let firstPass = at(11, 1, 1, 45)
        let secondPass = firstPass.addingTimeInterval(3600)
        #expect(next(window, after: at(11, 1, 0, 0)) == at(11, 1, 1, 30))
        #expect(Condition.schedule(window).evaluate(in: environment(firstPass)) == .yes)
        #expect(Condition.schedule(window).evaluate(in: environment(secondPass)) == .yes)
        #expect(next(window, after: secondPass) == at(11, 1, 2, 30))
        #expect(Condition.schedule(window).evaluate(in: environment(at(11, 1, 2, 30))) == .no)
    }

    @Test("An overnight window belongs to the day it starts on, across the change, and skips other days")
    func overnightAcrossSpringForward() {
        // Saturdays 22:00 to 06:00. The night of 2026-03-07 is an hour shorter.
        let night = ScheduleCondition(startMinute: 1320, endMinute: 360, weekdays: [7])
        #expect(next(night, after: at(3, 7, 12, 0)) == at(3, 7, 22, 0))
        #expect(next(night, after: at(3, 7, 22, 0)) == at(3, 8, 6, 0))
        #expect(next(night, after: at(3, 8, 6, 0)) == at(3, 14, 22, 0), "Sunday night isn't selected")
        #expect(Condition.schedule(night).evaluate(in: environment(at(3, 8, 5, 59))) == .yes)
        #expect(Condition.schedule(night).evaluate(in: environment(at(3, 8, 6, 0))) == .no)
    }

    @Test("An overnight window across the fall-back night lasts the extra hour")
    func overnightAcrossFallBack() {
        let night = ScheduleCondition(startMinute: 1320, endMinute: 360, weekdays: [7])
        #expect(next(night, after: at(10, 31, 22, 0)) == at(11, 1, 6, 0))
        #expect(Condition.schedule(night).evaluate(in: environment(at(11, 1, 5, 59))) == .yes)
    }

    @Test("A date range's days are wall-clock days, including the short and long ones")
    func dateRangeAcrossChange() {
        let range = DateRangeCondition(start: at(3, 8, 0), end: at(3, 8, 0))
        #expect(Condition.dateRange(range).evaluate(in: environment(at(3, 8, 23, 59))) == .yes)
        #expect(Condition.dateRange(range).evaluate(in: environment(at(3, 9, 0, 0))) == .no)
        #expect(range.nextChange(after: at(3, 7, 12), calendar: Self.calendar) == at(3, 8, 0))
        #expect(range.nextChange(after: at(3, 8, 12), calendar: Self.calendar) == at(3, 9, 0))
    }
}
