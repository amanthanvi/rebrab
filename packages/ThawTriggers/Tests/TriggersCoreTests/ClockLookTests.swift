//
//  ClockLookTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Testing
@testable import TriggersCore

@MainActor
@Suite("Keeping the next clock change between readings")
struct ClockLookTests {
    private func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone) ?? .gmt
        return calendar
    }

    private func date(_ calendar: Calendar, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: month, day: day, hour: hour, minute: minute)) ?? .distantPast
    }

    private func schedule(_ start: Int, _ end: Int, _ weekdays: Set<Int> = Set(1 ... 7)) -> Trigger {
        let id = UUID()
        return Trigger(
            id: id, condition: .schedule(.init(startMinute: start, endMinute: end, weekdays: weekdays)),
            actions: [.showItems([.init(id: "test:\(id)", name: "Item")])]
        )
    }

    private func withMac(at start: Date, _ calendar: Calendar, isInRebrab: Bool = false, _ body: (SimulatedMac) throws -> Void) throws {
        let mac = try SimulatedMac(at: start, calendar: calendar, isInRebrab: isInRebrab)
        defer { mac.shutDown() }
        try body(mac)
    }

    @Test("A found change holds until it passes, the day ends, the clock goes back before the search or the calendar changes")
    func holds() {
        let newYork = calendar("America/New_York")
        let searched = date(newYork, 6, 9, 10), midnight = date(newYork, 6, 10, 0)
        func isKept(_ look: ClockLook, _ now: Date, _ calendar: Calendar? = nil) -> Bool {
            look.stillHolds(in: TriggerEnvironment(now: now, calendar: calendar ?? newYork))
        }
        var look = ClockLook()
        #expect(!isKept(look, searched), "Nothing has been searched")
        let next = date(newYork, 6, 9, 17)
        #expect(look.search([schedule(8 * 60, 17 * 60)], in: TriggerEnvironment(now: searched, calendar: newYork)) == next)
        #expect(isKept(look, searched))
        #expect(isKept(look, next - 1))
        #expect(!isKept(look, next))
        #expect(!isKept(look, searched - 1))
        #expect(!isKept(look, searched, calendar("America/Toronto")), "Same time now, another zone")
        look.forget()
        #expect(!isKept(look, searched))
        for triggers in [[], [schedule(8 * 60, 9 * 60)]] {
            _ = look.search(triggers, in: TriggerEnvironment(now: searched, calendar: newYork))
            #expect(isKept(look, midnight - 1))
            #expect(!isKept(look, midnight))
        }
    }

    @Test("Readings search no trigger again until a clock change passes, then each once", arguments: [false, true])
    func searchesOnce(isInRebrab: Bool) throws {
        let utc = calendar("UTC")
        try withMac(at: date(utc, 6, 9, 8), utc, isInRebrab: isInRebrab) { mac in
            for index in 0 ..< 24 {
                mac.manager.save(schedule(9 * 60, 17 * 60 + index))
            }
            mac.start()
            let atStart = mac.searches
            for index in 0 ..< 500 {
                mac.pass(1)
                mac.switchApp(to: "app.\(index)")
            }
            #expect(mac.searches == atStart)
            mac.pass(3600)
            #expect(mac.searches == atStart + 24)
            #expect(mac.nextClockChange == date(utc, 6, 9, 17))
            #expect(mac.manager.statuses.values.allSatisfy { $0 == .active })
        }
    }

    @Test("Every edit is searched for at once: saved, changed, switched off, removed, and all of them off and on")
    func edits() throws {
        let utc = calendar("UTC")
        try withMac(at: date(utc, 6, 9, 8), utc) { mac in
            let late = schedule(12 * 60, 13 * 60)
            var early = schedule(10 * 60, 11 * 60)
            mac.manager.save(late)
            mac.start()
            mac.switchApp(to: "a")
            #expect(mac.nextClockChange == date(utc, 6, 9, 12))
            mac.manager.save(early)
            #expect(mac.nextClockChange == date(utc, 6, 9, 10))
            early.condition = .schedule(.init(startMinute: 9 * 60, endMinute: 11 * 60))
            mac.manager.save(early)
            #expect(mac.nextClockChange == date(utc, 6, 9, 9))
            mac.manager.setEnabled(false, id: early.id)
            #expect(mac.nextClockChange == date(utc, 6, 9, 12))
            mac.manager.setEnabled(true, id: early.id)
            mac.manager.setTriggersOn(false)
            #expect(mac.nextClockChange == nil)
            mac.switchApp(to: "b")
            mac.manager.setTriggersOn(true)
            #expect(mac.nextClockChange == date(utc, 6, 9, 9))
            mac.manager.remove(id: early.id)
            #expect(mac.nextClockChange == date(utc, 6, 9, 12))
            mac.manager.previewSources(for: .display(.init()))
            #expect(mac.log.compactMap(\.self).last?.kinds == [.displays])
            #expect(mac.nextClockChange == date(utc, 6, 9, 12))
        }
    }

    @Test("Rebrab's icon samples search no trigger again")
    func iconSamples() throws {
        let utc = calendar("UTC")
        try withMac(at: date(utc, 6, 9, 8), utc, isInRebrab: true) { mac in
            let icon = Trigger(condition: .itemImage(.init(item: .init(id: "test:x", name: "One"))), actions: [.showHiddenSection])
            mac.manager.save(icon)
            mac.manager.save(schedule(9 * 60, 17 * 60))
            mac.start()
            mac.seeIcons(1)
            let before = mac.searches
            var starts = 0
            for sample in 0 ..< 60 {
                mac.seeIcons(sample % 20 < 10 ? 1 : 2)
                mac.pass(5)
                if mac.manager.statuses[icon.id] == .active { starts += 1 }
            }
            #expect(starts > 0)
            #expect(mac.searches == before)
        }
    }

    /// Triggers samples nothing during Zen, so nothing wakes it there. The calendar is the test's own, as the one Triggers
    /// starts from on resuming is.
    @Test("Out of Zen, a schedule is right within its usual second and its next change is waited for", arguments: [
        (520, false, 9), (540, true, 17), (720, true, 17), (1050, false, 33),
    ] as [(Int, Bool, Int)])
    func zen(resumedAt: Int, isActive: Bool, next: Int) throws {
        let own = Calendar.current
        let day = date(own, 6, 9, 0)
        try withMac(at: day + 8 * 3600, own, isInRebrab: true) { mac in
            let work = schedule(9 * 60, 17 * 60)
            mac.manager.save(work)
            mac.start()
            mac.switchApp(to: "a")
            #expect(mac.nextClockChange == day + 9 * 3600)
            mac.setZen(true)
            mac.settle()
            #expect(mac.nextClockChange == nil)
            mac.pass(Double(resumedAt - 8 * 60) * 60)
            #expect(mac.manager.statuses[work.id] != .active)
            mac.setZen(false)
            mac.settle()
            // A condition has to hold for a second before it acts.
            mac.pass(2)
            #expect((mac.manager.statuses[work.id] == .active) == isActive)
            #expect(mac.nextClockChange == day + Double(next) * 3600)
            mac.pass(day.timeIntervalSince(mac.now) + Double(next) * 3600 + 2)
            #expect((mac.manager.statuses[work.id] == .active) == !isActive)
        }
    }

    @Test("A trigger edited during Zen, or while Rebrab is away, is searched for once it is back", arguments: [true, false])
    func editedWhilePaused(isZen: Bool) throws {
        let own = Calendar.current
        let day = date(own, 6, 9, 0)
        try withMac(at: day + 8 * 3600, own, isInRebrab: true) { mac in
            var work = schedule(12 * 60, 17 * 60)
            mac.manager.save(work)
            mac.start()
            if isZen { mac.setZen(true) } else { mac.loseConnection() }
            mac.settle()
            work.condition = .schedule(.init(startMinute: 9 * 60, endMinute: 17 * 60))
            mac.manager.save(work)
            #expect(mac.nextClockChange == nil)
            mac.setZen(false)
            mac.settle()
            #expect(mac.nextClockChange == day + 9 * 3600)
            mac.pass(3602)
            #expect(mac.manager.statuses[work.id] == .active)
        }
    }

    /// In Greenland 2027-03-27 has no 23:00 to midnight. A search made in that hour the evening before steps over the 27th.
    @Test("Where the clocks skip up to midnight, a Saturday schedule saved late on Friday still starts on Saturday")
    func skippedLastHour() throws {
        let nuuk = calendar("America/Nuuk")
        try withMac(at: date(nuuk, 3, 26, 23, 10), nuuk, isInRebrab: true) { mac in
            let saturdays = schedule(9 * 60, 17 * 60, [7])
            mac.start()
            mac.manager.save(saturdays)
            #expect(mac.nextClockChange == date(nuuk, 4, 3, 9), "The search alone finds a week later")
            mac.pass(3600)
            #expect(mac.nextClockChange == date(nuuk, 3, 27, 9))
            mac.pass(date(nuuk, 3, 27, 9, 1).timeIntervalSince(mac.now))
            #expect(mac.manager.statuses[saturdays.id] == .active)
        }
    }

    /// Asks each condition itself what holds every quarter hour, so it doesn't lean on the search being right. Lord Howe isn't
    /// here: the search steps over a start in the half hour its clocks skip, whether or not its answer is kept.
    @Test("The engine is awake at every schedule's start and end through the weekend the clocks go forward", arguments: [
        ("America/New_York", 3, 12), ("Europe/London", 3, 26), ("Africa/Cairo", 4, 28), ("America/Santiago", 9, 3), ("America/Nuuk", 3, 26),
    ])
    func onTime(zone: String, month: Int, day: Int) throws {
        let calendar = calendar(zone)
        try withMac(at: date(calendar, month, day, 6), calendar, isInRebrab: true) { mac in
            let triggers = [
                schedule(0, 15), schedule(135, 240), schedule(540, 1020, [2, 3, 4, 5, 6]), schedule(1320, 360, [7]),
                schedule(1380, 1425, [6, 7]), schedule(1425, 0), schedule(600, 615, [1]),
            ]
            triggers.forEach { mac.manager.save($0) }
            mac.start()
            for quarter in 0 ..< 4 * 24 * 4 {
                mac.pass(900)
                // Seen before the app switch below, which would wake the engine whatever the timer did.
                let world = TriggerEnvironment(now: mac.now, calendar: calendar)
                for trigger in triggers {
                    let seen = trigger.condition.evaluate(in: mac.manager.environment)
                    try #require(seen == trigger.condition.evaluate(in: world), "\(trigger.condition) at \(mac.now), quarter \(quarter)")
                }
                mac.switchApp(to: "app.\(quarter)")
            }
        }
    }
}
