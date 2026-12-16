//
//  ConditionTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import TriggersCore

@Suite("Conditions")
struct ConditionTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// 2026-11-23 is a Monday.
    private func date(_ day: Int, _ hour: Int = 12, _ minute: Int = 0, month: Int = 11) -> Date {
        Self.calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    private func environment(at now: Date = Date(timeIntervalSince1970: 1_800_000_000)) -> TriggerEnvironment {
        TriggerEnvironment(now: now, calendar: Self.calendar)
    }

    // MARK: Truth

    @Test("All-of: one no settles it, unknown beats yes")
    func allOf() {
        #expect(Truth.all([.yes, .yes]) == .yes)
        #expect(Truth.all([.yes, .unknown]) == .unknown)
        #expect(Truth.all([.unknown, .no]) == .no)
        #expect(Truth.all([]) == .yes)
    }

    @Test("Any-of: one yes settles it, unknown beats no")
    func anyOf() {
        #expect(Truth.any([.no, .no]) == .no)
        #expect(Truth.any([.no, .unknown]) == .unknown)
        #expect(Truth.any([.unknown, .yes]) == .yes)
        #expect(Truth.any([]) == .no)
    }

    // MARK: Battery and power

    @Test("Battery level compares with the threshold, strictly", arguments: [
        (Threshold.below, 20, 19, Truth.yes), (.below, 20, 20, .no), (.above, 80, 81, .yes), (.above, 80, 80, .no),
    ])
    func batteryLevel(threshold: Threshold, percent: Int, level: Int, expected: Truth) {
        var env = environment()
        env.battery = .present(level: level, source: .battery, isCharging: false)
        #expect(Condition.batteryLevel(.init(threshold: threshold, percent: percent)).evaluate(in: env) == expected)
    }

    @Test("A match that has begun lasts until the level is two points past the threshold")
    func batteryHysteresis() {
        var env = environment()
        let low = Condition.batteryLevel(.init(threshold: .below, percent: 20))
        let high = Condition.batteryLevel(.init(threshold: .above, percent: 80))
        env.battery = .present(level: 21, source: .battery, isCharging: false)
        #expect(low.evaluate(in: env) == .no)
        #expect(low.evaluate(in: env, isActive: true) == .yes)
        env.battery = .present(level: 22, source: .battery, isCharging: false)
        #expect(low.evaluate(in: env, isActive: true) == .no)
        env.battery = .present(level: 79, source: .battery, isCharging: false)
        #expect(high.evaluate(in: env) == .no)
        #expect(high.evaluate(in: env, isActive: true) == .yes)
        env.battery = .present(level: 78, source: .battery, isCharging: false)
        #expect(high.evaluate(in: env, isActive: true) == .no)
        #expect(Condition.all([low, high]).evaluate(in: env, isActive: true) == .no)
    }

    @Test("An overnight window's end today is the next change after midnight")
    func overnightEndAfterMidnight() {
        // Every day 22:00 to 07:00. At 00:00 the window that began yesterday is still open.
        let night = Condition.schedule(.init(startMinute: 1320, endMinute: 420, weekdays: Set(1 ... 7)))
        #expect(night.evaluate(in: environment(at: date(24, 0, 0))) == .yes)
        #expect(night.nextClockChange(after: date(24, 0, 0), calendar: Self.calendar) == date(24, 7, 0))
        #expect(night.nextClockChange(after: date(24, 7, 0), calendar: Self.calendar) == date(24, 22, 0))
        // Only Mondays: the night that began Monday ends Tuesday at 07:00.
        let mondayNight = Condition.schedule(.init(startMinute: 1320, endMinute: 420, weekdays: [2]))
        #expect(mondayNight.nextClockChange(after: date(24, 0, 0), calendar: Self.calendar) == date(24, 7, 0))
        #expect(mondayNight.nextClockChange(after: date(24, 7, 0), calendar: Self.calendar) == date(30, 22, 0))
    }

    @Test("A schedule's next change skips days it doesn't apply to")
    func scheduleNextChangeRespectsWeekdays() {
        // Mondays only, 09:00 to 17:00. 2026-11-23 is a Monday.
        let mondays = Condition.schedule(.init(startMinute: 540, endMinute: 1020, weekdays: [2]))
        #expect(mondays.nextClockChange(after: date(23, 17, 0), calendar: Self.calendar) == date(30, 9, 0))
        #expect(mondays.nextClockChange(after: date(24, 8, 0), calendar: Self.calendar) == date(30, 9, 0))
    }

    @Test("A Mac without a battery never has a low one, and an unread one is unknown")
    func batteryAbsent() {
        var env = environment()
        let low = Condition.batteryLevel(.init(threshold: .below, percent: 20))
        #expect(low.evaluate(in: env) == .unknown)
        env.battery = .absent
        #expect(low.evaluate(in: env) == .no)
        #expect(Condition.power(.init(kind: .onPower)).evaluate(in: env) == .yes)
        #expect(Condition.power(.init(kind: .onBattery)).evaluate(in: env) == .no)
    }

    @Test("Power source and charging")
    func power() {
        var env = environment()
        env.battery = .present(level: 50, source: .adapter, isCharging: true)
        #expect(Condition.power(.init(kind: .onPower)).evaluate(in: env) == .yes)
        #expect(Condition.power(.init(kind: .charging)).evaluate(in: env) == .yes)
        #expect(Condition.power(.init(kind: .onBattery)).evaluate(in: env) == .no)
        env.battery = .present(level: 50, source: .battery, isCharging: false)
        #expect(Condition.power(.init(kind: .onBattery)).evaluate(in: env) == .yes)
        #expect(Condition.power(.init(kind: .charging)).evaluate(in: env) == .no)
    }

    // MARK: Wi-Fi

    @Test("A network name that can't be read is unknown, not a different network")
    func wifi() {
        var env = environment()
        let home = Condition.wifi(.init(kind: .connectedTo, networks: ["Home", "Office"]))
        #expect(home.evaluate(in: env) == .unknown)
        env.wifi = .connected(ssid: "Office")
        #expect(home.evaluate(in: env) == .yes)
        env.wifi = .connected(ssid: "Cafe")
        #expect(home.evaluate(in: env) == .no)
        env.wifi = .connected(ssid: nil)
        #expect(home.evaluate(in: env) == .unknown)
        env.wifi = .notConnected
        #expect(home.evaluate(in: env) == .no)
    }

    @Test("An unlisted network requires a real SSID. A missing reading never means away.")
    func connectedElsewhere() throws {
        var env = environment()
        let elsewhere = Condition.wifi(.init(kind: .connectedElsewhere, networks: ["Home", "Studio, upstairs", " Home "]))
        let any = Condition.wifi(.init(kind: .anyNetwork))
        #expect(elsewhere.isValid)
        #expect(elsewhere.requiredPermissions == [.location])
        #expect(any.requiredPermissions.isEmpty)
        #expect(any.isValid)
        for reading in [WiFiReading.unknown, .connected(ssid: nil), .connected(ssid: "")] {
            env.wifi = reading
            #expect(elsewhere.evaluate(in: env) == .unknown)
            #expect(any.evaluate(in: env) == (reading == .unknown ? .unknown : .yes))
        }
        for reading in [WiFiReading.off, .notConnected] {
            env.wifi = reading
            #expect(elsewhere.evaluate(in: env) == .no)
            #expect(any.evaluate(in: env) == .no)
        }
        for ssid in ["Home", "Studio, upstairs", " Home "] {
            env.wifi = .connected(ssid: ssid)
            #expect(elsewhere.evaluate(in: env) == .no)
        }
        env.wifi = .connected(ssid: "Cafe")
        #expect(elsewhere.evaluate(in: env) == .yes)
        #expect(any.evaluate(in: env) == .yes)
        for list in [[], [""], ["Home", " "]] {
            let empty = Condition.wifi(.init(kind: .connectedElsewhere, networks: list))
            #expect(!empty.isValid)
            #expect(empty.evaluate(in: env) == .unknown)
        }
        let data = try JSONEncoder().encode(elsewhere)
        #expect(try JSONDecoder().decode(Condition.self, from: data) == elsewhere)
    }

    @Test("Not connected needs no name, so no permission")
    func wifiNotConnected() {
        var env = environment()
        let offline = Condition.wifi(.init(kind: .notConnected))
        env.wifi = .notConnected
        #expect(offline.evaluate(in: env) == .yes)
        env.wifi = .connected(ssid: nil)
        #expect(offline.evaluate(in: env) == .no)
        #expect(offline.requiredPermissions.isEmpty)
        #expect(Condition.wifi(.init(kind: .connectedTo, networks: ["Home"])).requiredPermissions == [.location])
    }

    // MARK: Place

    @Test("Inside and outside a place, and no answer without permission or a usable fix")
    func place() {
        let place = PlaceCondition(name: "Home", latitude: 51.5, longitude: -0.12, radius: 200, isInside: true)
        var env = environment()
        #expect(Condition.place(place).evaluate(in: env) == .unknown)
        env.permissions[.location] = .granted
        env.location = .fix(latitude: 51.5005, longitude: -0.12, accuracy: 20)
        #expect(Condition.place(place).evaluate(in: env) == .yes)
        var outside = place
        outside.isInside = false
        #expect(Condition.place(outside).evaluate(in: env) == .no)
        env.location = .fix(latitude: 51.52, longitude: -0.12, accuracy: 20)
        #expect(Condition.place(place).evaluate(in: env) == .no)
        #expect(Condition.place(outside).evaluate(in: env) == .yes)
        env.location = .fix(latitude: 51.52, longitude: -0.12, accuracy: 5000)
        #expect(Condition.place(place).evaluate(in: env) == .no, "Too coarse to start on")
        #expect(Condition.place(place).evaluate(in: env, isActive: true) == .yes, "and too coarse to stop on")
        #expect(Condition.place(outside).evaluate(in: env, isActive: true) == .yes)
        env.permissions[.location] = .denied
        env.location = .fix(latitude: 51.5, longitude: -0.12, accuracy: 20)
        #expect(Condition.place(place).evaluate(in: env) == .unknown)
    }

    @Test("A coarse fix still answers when its whole circle of doubt is on one side of the place")
    func coarseFixesThatAreDefinite() {
        let office = PlaceCondition(name: "Office", latitude: 51.5, longitude: -0.12, radius: 200, isInside: true)
        var env = environment()
        env.permissions[.location] = .granted
        // About 30 km away, known to 1.5 km.
        env.location = .fix(latitude: 51.77, longitude: -0.12, accuracy: 1500)
        #expect(Condition.place(office).evaluate(in: env, isActive: true) == .no, "Even a trigger that was acting")
        var away = office
        away.isInside = false
        #expect(Condition.place(away).evaluate(in: env) == .yes)
        // A big place, and a fix wholly inside it.
        let campus = PlaceCondition(name: "Campus", latitude: 51.5, longitude: -0.12, radius: 5000, isInside: true)
        env.location = .fix(latitude: 51.5, longitude: -0.12, accuracy: 1500)
        #expect(Condition.place(campus).evaluate(in: env) == .yes)
        // A circle across the edge changes nothing.
        env.location = .fix(latitude: 51.5, longitude: -0.12, accuracy: 6000)
        #expect(Condition.place(campus).evaluate(in: env) == .no)
        #expect(Condition.place(campus).evaluate(in: env, isActive: true) == .yes)
    }

    @Test("A small place can be entered with a fix as good as its radius")
    func smallPlace() {
        let desk = PlaceCondition(name: "Desk", latitude: 51.5, longitude: -0.12, radius: 50, isInside: true)
        var env = environment()
        env.permissions[.location] = .granted
        // About 22 m north of the centre, known to 40 m: no circle of doubt fits inside 50 m, but the fix is good enough.
        env.location = .fix(latitude: 51.5002, longitude: -0.12, accuracy: 40)
        #expect(Condition.place(desk).evaluate(in: env) == .yes)
        // About 111 m north, known to 40 m: outside.
        env.location = .fix(latitude: 51.501, longitude: -0.12, accuracy: 40)
        #expect(Condition.place(desk).evaluate(in: env, isActive: true) == .no)
        // Coarser than the place: the whole circle has to decide, and here it straddles the edge.
        env.location = .fix(latitude: 51.5002, longitude: -0.12, accuracy: 100)
        #expect(Condition.place(desk).evaluate(in: env) == .no)
        #expect(Condition.place(desk).evaluate(in: env, isActive: true) == .yes)
    }

    @Test("Distance over the sphere is close to the known one")
    func distance() {
        let london = PlaceCondition(latitude: 51.5074, longitude: -0.1278)
        let paris = london.distance(latitude: 48.8566, longitude: 2.3522)
        #expect(abs(paris - 343_500) < 3000)
        #expect(london.distance(latitude: 51.5074, longitude: -0.1278) < 0.001)
    }

    // MARK: Time

    @Test("A day window applies on the chosen weekdays only")
    func scheduleDaytime() {
        // Monday through Friday, 09:00 to 17:00.
        let work = Condition.schedule(.init(startMinute: 540, endMinute: 1020, weekdays: [2, 3, 4, 5, 6]))
        #expect(work.evaluate(in: environment(at: date(23, 9, 0))) == .yes)
        #expect(work.evaluate(in: environment(at: date(23, 16, 59))) == .yes)
        #expect(work.evaluate(in: environment(at: date(23, 17, 0))) == .no)
        #expect(work.evaluate(in: environment(at: date(23, 8, 59))) == .no)
        // Saturday the 28th.
        #expect(work.evaluate(in: environment(at: date(28, 12, 0))) == .no)
    }

    @Test("A window past midnight belongs to the day it starts on")
    func scheduleOvernight() {
        // Friday 22:00 to 06:00.
        let night = Condition.schedule(.init(startMinute: 1320, endMinute: 360, weekdays: [6]))
        #expect(night.evaluate(in: environment(at: date(27, 23, 0))) == .yes)
        #expect(night.evaluate(in: environment(at: date(28, 5, 59))) == .yes)
        #expect(night.evaluate(in: environment(at: date(28, 6, 0))) == .no)
        #expect(night.evaluate(in: environment(at: date(28, 23, 0))) == .no)
        #expect(night.evaluate(in: environment(at: date(27, 5, 0))) == .no)
    }

    @Test("The next change of a schedule is its next start or end, so no polling is needed")
    func scheduleNextChange() {
        let work = Condition.schedule(.init(startMinute: 540, endMinute: 1020, weekdays: Set(1 ... 7)))
        #expect(work.nextClockChange(after: date(23, 8, 0), calendar: Self.calendar) == date(23, 9, 0))
        #expect(work.nextClockChange(after: date(23, 9, 0), calendar: Self.calendar) == date(23, 17, 0))
        #expect(work.nextClockChange(after: date(23, 17, 0), calendar: Self.calendar) == date(24, 9, 0))
        #expect(Condition.appRunning(.init(bundleID: "a", name: "A")).nextClockChange(after: date(23), calendar: Self.calendar) == nil)
    }

    @Test("A date range includes both end days, and either end may be open")
    func dateRange() {
        let range = Condition.dateRange(.init(start: date(24), end: date(26)))
        #expect(range.evaluate(in: environment(at: date(23, 23, 59))) == .no)
        #expect(range.evaluate(in: environment(at: date(24, 0, 0))) == .yes)
        #expect(range.evaluate(in: environment(at: date(26, 23, 59))) == .yes)
        #expect(range.evaluate(in: environment(at: date(27, 0, 0))) == .no)
        #expect(Condition.dateRange(.init(start: date(24), end: nil)).evaluate(in: environment(at: date(1, month: 12))) == .yes)
        #expect(Condition.dateRange(.init(start: nil, end: date(26))).evaluate(in: environment(at: date(2))) == .yes)
        #expect(range.nextClockChange(after: date(23), calendar: Self.calendar) == date(24, 0, 0))
        #expect(range.nextClockChange(after: date(25), calendar: Self.calendar) == date(27, 0, 0))
        #expect(range.nextClockChange(after: date(28), calendar: Self.calendar) == nil)
    }

    @Test("A weekday window applies on each chosen day alone, to the minute (TRG-010)", arguments: 1 ... 7)
    func scheduleEachWeekdayAlone(weekday: Int) {
        // 09:00 to 18:23 on one weekday. 2026-11-22 is a Sunday, weekday 1, so the day of weekday n is 21 + n.
        let window = Condition.schedule(.init(startMinute: 540, endMinute: 1103, weekdays: [weekday]))
        for other in 1 ... 7 {
            let expected: Truth = other == weekday ? .yes : .no
            #expect(window.evaluate(in: environment(at: date(21 + other, 12, 0))) == expected, "weekday \(other) of a window on \(weekday)")
        }
        let day = 21 + weekday
        #expect(window.evaluate(in: environment(at: date(day, 8, 59))) == .no)
        #expect(window.evaluate(in: environment(at: date(day, 9, 0))) == .yes)
        #expect(window.evaluate(in: environment(at: date(day, 18, 22))) == .yes)
        #expect(window.evaluate(in: environment(at: date(day, 18, 23))) == .no)
    }

    @Test("A window's next change skips the days it doesn't apply to, from the minute it ends (TRG-010)")
    func weekdayWindowNextChange() {
        let weekdays = Condition.schedule(.init(startMinute: 540, endMinute: 1103, weekdays: [2, 3, 4, 5, 6]))
        // Friday the 27th: it ends at 18:23, then waits out the weekend for Monday the 30th.
        #expect(weekdays.nextClockChange(after: date(27, 9, 0), calendar: Self.calendar) == date(27, 18, 23))
        #expect(weekdays.nextClockChange(after: date(27, 18, 23), calendar: Self.calendar) == date(30, 9, 0))
        #expect(weekdays.nextClockChange(after: date(28, 12, 0), calendar: Self.calendar) == date(30, 9, 0))
        #expect(weekdays.nextClockChange(after: date(29, 12, 0), calendar: Self.calendar) == date(30, 9, 0))
        let weekend = Condition.schedule(.init(startMinute: 540, endMinute: 1103, weekdays: [1, 7]))
        #expect(weekend.nextClockChange(after: date(27, 12, 0), calendar: Self.calendar) == date(28, 9, 0))
        #expect(weekend.nextClockChange(after: date(28, 18, 23), calendar: Self.calendar) == date(29, 9, 0))
        #expect(weekend.nextClockChange(after: date(29, 18, 23), calendar: Self.calendar) == date(5, 9, 0, month: 12))
    }

    @Test("An Until date alone is true through that whole day and false after, with one change left (TRG-011)")
    func untilDateAlone() {
        let until = Condition.dateRange(.init(start: nil, end: date(26)))
        for moment in [date(1), date(26, 0, 0), date(26, 12, 0), date(26, 23, 59)] {
            #expect(until.evaluate(in: environment(at: moment)) == .yes, "\(moment)")
        }
        for moment in [date(27, 0, 0), date(27, 12, 0), date(5, month: 12)] {
            #expect(until.evaluate(in: environment(at: moment)) == .no, "\(moment)")
        }
        #expect(until.nextClockChange(after: date(20), calendar: Self.calendar) == date(27, 0, 0))
        #expect(until.nextClockChange(after: date(26, 12, 0), calendar: Self.calendar) == date(27, 0, 0))
        #expect(until.nextClockChange(after: date(27, 0, 0), calendar: Self.calendar) == nil)
        // A start alone has no end, so once begun it has no change left.
        let from = Condition.dateRange(.init(start: date(24), end: nil))
        #expect(from.nextClockChange(after: date(24, 12, 0), calendar: Self.calendar) == nil)
    }

    @Test("A range that leaves out today is false today, and waits for its start or is over (TRG-011)")
    func rangeThatLeavesOutToday() {
        let today = environment(at: date(23, 12, 0))
        // Still to come: 25th to 27th.
        let ahead = Condition.dateRange(.init(start: date(25), end: date(27)))
        #expect(ahead.evaluate(in: today) == .no)
        #expect(ahead.nextClockChange(after: date(23, 12, 0), calendar: Self.calendar) == date(25, 0, 0))
        #expect(ahead.evaluate(in: environment(at: date(25, 0, 0))) == .yes)
        // Over: 20th to 22nd, and an Until date of the 22nd.
        let over = Condition.dateRange(.init(start: date(20), end: date(22)))
        #expect(over.evaluate(in: today) == .no)
        #expect(over.evaluate(in: environment(at: date(22, 23, 59))) == .yes)
        #expect(over.nextClockChange(after: date(23, 12, 0), calendar: Self.calendar) == nil)
        let untilYesterday = Condition.dateRange(.init(start: nil, end: date(22)))
        #expect(untilYesterday.evaluate(in: today) == .no)
        #expect(untilYesterday.nextClockChange(after: date(23, 12, 0), calendar: Self.calendar) == nil)
        // A From date tomorrow, and a single day that isn't today.
        let fromTomorrow = Condition.dateRange(.init(start: date(24), end: nil))
        #expect(fromTomorrow.evaluate(in: today) == .no)
        #expect(fromTomorrow.nextClockChange(after: date(23, 12, 0), calendar: Self.calendar) == date(24, 0, 0))
        let oneDay = Condition.dateRange(.init(start: date(25), end: date(25)))
        #expect(oneDay.evaluate(in: today) == .no)
        #expect(oneDay.evaluate(in: environment(at: date(25, 12, 0))) == .yes)
        #expect(oneDay.evaluate(in: environment(at: date(26, 0, 0))) == .no)
    }

    // MARK: Displays

    @Test("Display connected, disconnected and counted")
    func displays() {
        var env = environment()
        let builtIn = DisplayReading(id: "1", name: "Built-in Display", isBuiltIn: true)
        let studio = DisplayReading(id: "2", name: "Studio Display", isBuiltIn: false)
        let anyExternal = Condition.display(.init(kind: .connected))
        #expect(anyExternal.evaluate(in: env) == .unknown)
        env.displays = [builtIn]
        #expect(anyExternal.evaluate(in: env) == .no)
        #expect(Condition.display(.init(kind: .disconnected)).evaluate(in: env) == .yes)
        env.displays = [builtIn, studio]
        #expect(anyExternal.evaluate(in: env) == .yes)
        #expect(Condition.display(.init(kind: .connected, name: "Studio Display")).evaluate(in: env) == .yes)
        #expect(Condition.display(.init(kind: .connected, name: "LG")).evaluate(in: env) == .no)
        #expect(Condition.display(.init(kind: .disconnected, name: "LG")).evaluate(in: env) == .yes)
        #expect(Condition.display(.init(kind: .countAtLeast, count: 2)).evaluate(in: env) == .yes)
        #expect(Condition.display(.init(kind: .countAtMost, count: 1)).evaluate(in: env) == .no)
    }

    // MARK: Apps

    @Test("App running uses the bundle identity, and frontmost only the frontmost app")
    func apps() {
        var env = environment()
        let running = Condition.appRunning(.init(bundleID: "test.editor", name: "Editor"))
        let frontmost = Condition.appFrontmost(.init(bundleID: "test.editor", name: "Editor"))
        #expect(running.evaluate(in: env) == .unknown)
        #expect(frontmost.evaluate(in: env) == .unknown)
        env.runningApps = ["test.other", "test.editor"]
        env.frontmostApp = "test.other"
        #expect(running.evaluate(in: env) == .yes)
        #expect(frontmost.evaluate(in: env) == .no)
        env.runningApps = ["test.editor.helper"]
        env.frontmostApp = "test.editor"
        #expect(running.evaluate(in: env) == .no)
        #expect(frontmost.evaluate(in: env) == .yes)
    }

    // MARK: Focus

    @Test("Focus needs its permission, and says only whether some Focus is on")
    func focus() {
        var env = environment()
        env.focus = .on
        #expect(Condition.focus(.init(isOn: true)).evaluate(in: env) == .unknown)
        env.permissions[.focus] = .granted
        #expect(Condition.focus(.init(isOn: true)).evaluate(in: env) == .yes)
        #expect(Condition.focus(.init(isOn: false)).evaluate(in: env) == .no)
        env.focus = .off
        #expect(Condition.focus(.init(isOn: false)).evaluate(in: env) == .yes)
        env.focus = .unknown
        #expect(Condition.focus(.init(isOn: false)).evaluate(in: env) == .unknown)
    }

    // MARK: Scripts

    @Test("A script says yes with 1, yes or true on its first line")
    func scriptOutput() {
        for output in ["1", "yes\n", " TRUE \nignored", "1\r\n"] {
            #expect(ScriptCondition.isYes(output: output), "\(output)")
        }
        for output in ["", "0", "no", "2", "\ntrue", "yes please"] {
            #expect(!ScriptCondition.isYes(output: output), "\(output)")
        }
    }

    @Test("One script run by two triggers with different timings has a reading for each")
    func scriptReadingKeys() {
        let quick = ScriptCondition(path: "/tmp/a.sh", intervalSeconds: 10, timeoutSeconds: 2)
        let slow = ScriptCondition(path: "/tmp/a.sh", intervalSeconds: 600, timeoutSeconds: 8)
        #expect(quick.readingKey != slow.readingKey)
        #expect(quick.readingKey == ScriptCondition(path: "/tmp/a.sh", intervalSeconds: 10, timeoutSeconds: 2).readingKey)
        var env = environment()
        env.scripts[quick.readingKey] = .yes
        env.scripts[slow.readingKey] = .no
        #expect(Condition.script(quick).evaluate(in: env) == .yes)
        #expect(Condition.script(slow).evaluate(in: env) == .no)
    }

    @Test("A script that has not run or failed is unknown")
    func scriptReadings() {
        var env = environment()
        let script = ScriptCondition(path: "/tmp/check.sh")
        let condition = Condition.script(script)
        #expect(condition.evaluate(in: env) == .unknown)
        env.scripts[script.readingKey] = .failed
        #expect(condition.evaluate(in: env) == .unknown)
        env.scripts[script.readingKey] = .yes
        #expect(condition.evaluate(in: env) == .yes)
        env.scripts[script.readingKey] = .no
        #expect(condition.evaluate(in: env) == .no)
        #expect(ScriptCondition(intervalSeconds: 1, timeoutSeconds: 99).clampedInterval == 5)
        #expect(ScriptCondition(intervalSeconds: 1, timeoutSeconds: 99).clampedTimeout == 10)
    }

    // MARK: Combinations

    @Test("All-of and any-of combine readings, with unknown kept apart from no")
    func combinations() {
        var env = environment()
        env.battery = .present(level: 10, source: .battery, isCharging: false)
        env.wifi = .connected(ssid: nil)
        let low = Condition.batteryLevel(.init(threshold: .below, percent: 20))
        let home = Condition.wifi(.init(kind: .connectedTo, networks: ["Home"]))
        let charging = Condition.power(.init(kind: .charging))
        #expect(Condition.all([low, home]).evaluate(in: env) == .unknown)
        #expect(Condition.all([low, charging]).evaluate(in: env) == .no)
        #expect(Condition.any([charging, home]).evaluate(in: env) == .unknown)
        #expect(Condition.any([charging, low]).evaluate(in: env) == .yes)
        #expect(Condition.all([low, .any([charging, low])]).evaluate(in: env) == .yes)
    }

    @Test("Permissions, sources and scripts are gathered from the whole tree")
    func gathering() {
        let tree = Condition.all([
            .batteryLevel(.init()),
            .any([.wifi(.init(kind: .connectedTo, networks: ["Home"])), .focus(.init())]),
            .script(.init(path: "/tmp/a.sh")),
        ])
        #expect(tree.requiredPermissions == [.location, .focus])
        #expect(tree.sources == [.power, .wifi, .focus, .scripts])
        #expect(tree.scripts.map(\.path) == ["/tmp/a.sh"])
    }

    @Test("Conditions must be filled in to be valid")
    func validity() {
        #expect(Condition.batteryLevel(.init(percent: 20)).isValid)
        #expect(!Condition.batteryLevel(.init(percent: 0)).isValid)
        #expect(!Condition.wifi(.init(kind: .connectedTo, networks: [])).isValid)
        #expect(Condition.wifi(.init(kind: .notConnected)).isValid)
        #expect(!Condition.place(.init()).isValid, "The default place is the middle of the ocean")
        #expect(Condition.place(.init(latitude: 51.5, longitude: -0.1)).isValid)
        #expect(!Condition.place(.init(latitude: 51.5, longitude: -0.1, radius: 5)).isValid)
        #expect(!Condition.schedule(.init(startMinute: 60, endMinute: 60)).isValid)
        #expect(!Condition.schedule(.init(weekdays: [])).isValid)
        #expect(!Condition.dateRange(.init()).isValid)
        #expect(!Condition.dateRange(.init(start: date(26), end: date(24))).isValid)
        #expect(!Condition.appRunning(.init()).isValid)
        #expect(!Condition.script(.init(path: "relative.sh")).isValid)
        #expect(!Condition.all([]).isValid)
    }

    @Test("A condition survives being saved and read back")
    func coding() throws {
        let condition = Condition.all([
            .batteryLevel(.init(threshold: .above, percent: 80)),
            .any([.wifi(.init(kind: .connectedTo, networks: ["Home"])), .schedule(.init())]),
            .place(.init(name: "Home", latitude: 51.5, longitude: -0.1)),
            .dateRange(.init(start: date(1), end: nil)),
        ])
        let data = try JSONEncoder().encode(condition)
        #expect(try JSONDecoder().decode(Condition.self, from: data) == condition)
    }
}
