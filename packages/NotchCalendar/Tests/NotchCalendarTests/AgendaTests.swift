//
//  AgendaTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import NotchCalendar
import NotchCoreUI
import Testing

private func near(_ value: TimeInterval?, _ expected: TimeInterval) -> Bool {
    value.map { abs($0 - expected) < 0.001 } ?? false
}

private func event(_ id: String, _ startMinutes: Double, _ endMinutes: Double, allDay: Bool = false, calendar: String = "c") -> AgendaEvent {
    makeEvent(id, startMinutes, endMinutes, allDay: allDay, calendar: calendar)
}

@Suite("The agenda: the current meeting, the next event and the room before it")
struct AgendaTests {
    @Test("A meeting in progress is current from its start until just before its end")
    func current() {
        let events = [event("a", -10, 20), event("b", 30, 60)]
        #expect(Agenda.moment(of: events, at: t0).current.map(\.id) == ["a"])
        #expect(Agenda.moment(of: events, at: t0.addingTimeInterval(-10 * 60)).current.map(\.id) == ["a"], "it is current at its start")
        #expect(Agenda.moment(of: events, at: t0.addingTimeInterval(20 * 60)).current.isEmpty, "and not at its end")
    }

    @Test("The next event is the first timed one to start after the moment, and an all-day event is never the next")
    func next() {
        let events = [event("late", 90, 100), event("day", -60, 600, allDay: true), event("soon", 20, 30), event("now", -5, 5)]
        let moment = Agenda.moment(of: events, at: t0)
        #expect(moment.next?.id == "soon")
        #expect(moment.current.map(\.id) == ["now"])
        #expect(moment.allDay.map(\.id) == ["day"])
        #expect(Agenda.moment(of: events, at: t0.addingTimeInterval(95 * 60)).next == nil)
    }

    @Test("The room before the next event counts from the end of the meeting in progress")
    func room() {
        let events = [event("a", -10, 20), event("b", 50, 60)]
        let during = Agenda.moment(of: events, at: t0)
        #expect(near(during.freeBeforeNext, 30 * 60), "from when the meeting ends, not from now")
        let after = Agenda.moment(of: events, at: t0.addingTimeInterval(25 * 60))
        #expect(near(after.freeBeforeNext, 25 * 60))
        let backToBack = Agenda.moment(of: [event("a", -10, 20), event("b", 20, 30)], at: t0)
        #expect(backToBack.freeBeforeNext == 0)
        let overlapping = Agenda.moment(of: [event("a", -10, 40), event("b", 20, 30)], at: t0)
        #expect(overlapping.freeBeforeNext == 0, "never below zero")
        #expect(Agenda.moment(of: [event("a", -10, 20)], at: t0).freeBeforeNext == nil)
    }

    @Test("Progress runs from 0 to 1 over the meeting, and remaining time never goes below zero")
    func progress() {
        let meeting = event("a", 0, 60)
        #expect(Agenda.progress(of: meeting, at: t0) == 0)
        #expect(Agenda.progress(of: meeting, at: t0.addingTimeInterval(15 * 60)) == 0.25)
        #expect(Agenda.progress(of: meeting, at: t0.addingTimeInterval(60 * 60)) == 1)
        #expect(Agenda.progress(of: meeting, at: t0.addingTimeInterval(-5)) == 0)
        #expect(Agenda.progress(of: meeting, at: t0.addingTimeInterval(7200)) == 1)
        #expect(Agenda.remaining(of: meeting, at: t0.addingTimeInterval(45 * 60)) == 15 * 60)
        #expect(Agenda.remaining(of: meeting, at: t0.addingTimeInterval(7200)) == 0)
        #expect(Agenda.progress(of: event("z", 5, 5), at: t0) == 0, "an empty event has no progress to show")
    }

    @Test("Of two overlapping meetings the one that started later is the headline")
    func headline() {
        let moment = Agenda.moment(of: [event("early", -30, 30), event("late", -5, 25)], at: t0)
        #expect(moment.headline?.id == "late")
        #expect(moment.current.map(\.id) == ["late", "early"])
    }

    @Test("The list holds what ends after the start and begins before the end, all-day first")
    func listing() {
        let events = [event("b", 30, 40), event("day", -600, 600, allDay: true), event("a", 5, 15), event("over", -50, -20), event("far", 2000, 2010)]
        let listed = Agenda.listed(events, from: t0, until: t0.addingTimeInterval(24 * 3600))
        #expect(listed.map(\.id) == ["day", "a", "b"])
    }

    @Test("Durations read as short spans, rounded up so 0 min is never shown with time left")
    func text() {
        #expect(AgendaText.span(0) == "now")
        #expect(AgendaText.span(1) == "1 min")
        #expect(AgendaText.span(59 * 60) == "59 min")
        #expect(AgendaText.span(60 * 60) == "1 h")
        #expect(AgendaText.span(65 * 60) == "1 h 5 min")
        #expect(AgendaText.span(-30) == "now")
        #expect(AgendaText.room(nil) == nil)
        #expect(AgendaText.room(10) == "No time before it")
        #expect(AgendaText.room(20 * 60) == "20 min free before it")
    }
}

@Suite("The timeline scrub")
struct AgendaScrubTests {
    @Test("The stops run from 15 minutes back to 60 ahead")
    func stops() {
        #expect(AgendaScrub.stops == [-15, 0, 15, 30, 45, 60])
        #expect(AgendaScrub.range == -15 ... 60)
    }

    @Test("A stop's date is that many minutes from now, clamped to the range")
    func dates() {
        #expect(AgendaScrub.date(offsetMinutes: 30, now: t0) == t0.addingTimeInterval(1800))
        #expect(AgendaScrub.date(offsetMinutes: -15, now: t0) == t0.addingTimeInterval(-900))
        #expect(AgendaScrub.date(offsetMinutes: -90, now: t0) == t0.addingTimeInterval(-900))
        #expect(AgendaScrub.date(offsetMinutes: 500, now: t0) == t0.addingTimeInterval(3600))
    }

    @Test("The window to read covers the whole scrub and a day ahead")
    func window() {
        let window = AgendaScrub.fetchWindow(now: t0)
        #expect(window.start == t0.addingTimeInterval(-900))
        #expect(window.end == t0.addingTimeInterval(24 * 3600))
        #expect(AgendaScrub.fetchWindow(now: t0, hoursAhead: 2).end == t0.addingTimeInterval(7200))
    }

    @Test("Looking at a later stop shows the meeting in progress then, and the room before the next")
    func scrubbedMoment() {
        let events = [event("a", 0, 30), event("b", 50, 60)]
        let atStop = Agenda.moment(of: events, at: AgendaScrub.date(offsetMinutes: 15, now: t0))
        #expect(atStop.current.map(\.id) == ["a"])
        #expect(near(atStop.freeBeforeNext, 20 * 60))
        let later = Agenda.moment(of: events, at: AgendaScrub.date(offsetMinutes: 45, now: t0))
        #expect(later.current.isEmpty)
        #expect(later.next?.id == "b")
        let back = Agenda.moment(of: [event("gone", -40, -16)], at: AgendaScrub.date(offsetMinutes: -15, now: t0))
        #expect(back.current.isEmpty, "a meeting that ended before the earliest stop isn't current at it")
    }
}

@Suite("The warning banner")
struct MeetingWarningTests {
    @Test("The warning begins the chosen number of minutes before a timed event, and never for an all-day one")
    func begins() {
        let meeting = event("a", 30, 60)
        #expect(MeetingWarning.begins(for: meeting, lead: 5) == t0.addingTimeInterval(25 * 60))
        #expect(MeetingWarning.begins(for: meeting, lead: 15) == t0.addingTimeInterval(15 * 60))
        #expect(MeetingWarning.begins(for: event("d", 0, 1440, allDay: true), lead: 5) == nil)
        #expect(MeetingWarning.begins(for: event("e", 10, 10), lead: 5) == t0.addingTimeInterval(5 * 60), "a zero-length event is warned about like any other")
        #expect(MeetingWarning.begins(for: meeting, lead: 7) == t0.addingTimeInterval(25 * 60), "a lead that isn't a choice is the default")
    }

    @Test("It is due from the lead until the start, once, and not for one already warned")
    func due() {
        let events = [event("a", 30, 60), event("b", 33, 60)]
        func due(_ minutes: Double, warned: Set<String> = [], lead: Int = 5) -> String? {
            MeetingWarning.due(events: events, now: t0.addingTimeInterval(minutes * 60), lead: lead, warned: warned)?.id
        }
        #expect(due(24.9) == nil)
        #expect(due(25) == "a")
        #expect(due(29.9) == "a")
        #expect(due(30) == "b", "at a's start it is no longer due; b's warning began at 28")
        #expect(due(26, warned: ["a"]) == nil)
        #expect(due(29, warned: ["a"]) == "b")
        #expect(due(10, lead: 30) == "a", "a longer lead warns earlier")
        #expect(due(59) == nil)
    }

    @Test("When several are due the one that starts first is warned about")
    func earliestFirst() {
        let events = [event("late", 8, 20), event("soon", 6, 20)]
        #expect(MeetingWarning.due(events: events, now: t0.addingTimeInterval(5 * 60), lead: 10, warned: [])?.id == "soon")
    }

    @Test("The next boundary is the soonest start, end or warning after now")
    func boundary() {
        let events = [event("a", -20, 10), event("b", 40, 70)]
        func next(_ minutes: Double, warns: Bool = true) -> Date? {
            MeetingWarning.nextBoundary(events: events, now: t0.addingTimeInterval(minutes * 60), lead: 5, warns: warns)
        }
        #expect(next(0) == t0.addingTimeInterval(10 * 60), "a meeting ending")
        #expect(next(10) == t0.addingTimeInterval(35 * 60), "b's warning")
        #expect(next(10, warns: false) == t0.addingTimeInterval(40 * 60), "without warnings, b's start")
        #expect(next(35) == t0.addingTimeInterval(40 * 60))
        #expect(next(40) == t0.addingTimeInterval(70 * 60))
        #expect(next(70) == nil)
        #expect(MeetingWarning.nextBoundary(events: [event("d", 0, 1440, allDay: true)], now: t0, lead: 5, warns: true) == nil)
    }

    @Test("The choices include the default, and a stored lead that isn't one falls back")
    func choices() {
        #expect(MeetingWarning.leadChoices.contains(MeetingWarning.defaultLead))
        #expect(MeetingWarning.validLead(10) == 10)
        #expect(MeetingWarning.validLead(0) == MeetingWarning.defaultLead)
        #expect(MeetingWarning.validLead(-5) == MeetingWarning.defaultLead)
        #expect(MeetingWarning.validLead(999) == MeetingWarning.defaultLead)
    }
}

@Suite("Access and the empty states")
struct CalendarAccessTests {
    @Test("What the app reports maps to a state, and only full access shows events")
    func mapping() {
        #expect(CalendarAccessState(.granted) == .granted)
        #expect(CalendarAccessState(.denied) == .denied)
        #expect(CalendarAccessState(.notAsked) == .notAsked)
        #expect(CalendarAccessState(.unknown) == .notAsked)
        #expect(CalendarAccessState.granted.emptyState == nil)
        #expect(CalendarAccessState.notAsked.emptyState == .waitingForAccess)
        #expect(CalendarAccessState.denied.emptyState == .noAccess)
    }

    @Test("Only a decline offers System Settings, and every state says what to do")
    func wording() {
        #expect(CalendarEmptyState.noAccess.offersSystemSettings)
        #expect(!CalendarEmptyState.waitingForAccess.offersSystemSettings)
        #expect(!CalendarEmptyState.nothingComing.offersSystemSettings)
        for state in [CalendarEmptyState.nothingComing, .waitingForAccess, .noAccess, .noCalendarsChosen] {
            #expect(!state.title.isEmpty && !state.detail.isEmpty)
        }
        #expect(CalendarEmptyState.noAccess.detail.contains("Write-only"))
        #expect(CalendarEmptyState.waitingForAccess.detail.contains("write-only"))
    }
}

@MainActor
@Suite("Settings")
struct CalendarSettingsTests {
    @Test("Nothing stored gives the defaults, and a stored value changes only its own setting")
    func defaults() throws {
        let suite = "CalendarSettingsTests-\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let defaults = NotchDefaults(store: store, module: "calendar")
        #expect(CalendarSettings(reading: defaults) == CalendarSettings())
        defaults.set(false, forKey: CalendarSetting.showsCalendarColors.rawValue)
        defaults.set(10, forKey: CalendarSetting.warningLeadMinutes.rawValue)
        var settings = CalendarSettings(reading: defaults)
        #expect(!settings.showsCalendarColors)
        #expect(settings.warningLeadMinutes == 10)
        #expect(settings.showsAllCalendars && settings.showsCurrentMeeting && settings.showsMeetingProgress && settings.warnsBeforeEvents)
        defaults.set(77, forKey: CalendarSetting.warningLeadMinutes.rawValue)
        #expect(CalendarSettings(reading: defaults).warningLeadMinutes == MeetingWarning.defaultLead)
        settings.chosenCalendars = ["b", "a"]
        settings.saveChosenCalendars(to: defaults)
        #expect(defaults.object(forKey: CalendarSetting.chosenCalendars.rawValue) as? [String] == ["a", "b"])
        #expect(CalendarSettings(reading: defaults).chosenCalendars == ["a", "b"])
    }

    @Test("The warning's banner length: 10 s by default, a stored choice read back, anything else the default")
    func warningBannerSeconds() throws {
        let suite = "CalendarSettingsTests-\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let defaults = NotchDefaults(store: store, module: "calendar")
        #expect(CalendarSettings(reading: defaults).warningBannerSeconds == 10)
        var settings = CalendarSettings()
        settings.warningBannerSeconds = 30
        CalendarModule.save(.warningBannerSeconds, from: settings, to: defaults)
        #expect(CalendarSettings(reading: defaults).warningBannerSeconds == 30)
        for stored in [3600.0, 0, -5] as [Any] + ["ten"] {
            defaults.set(stored, forKey: CalendarSetting.warningBannerSeconds.rawValue)
            #expect(CalendarSettings(reading: defaults).warningBannerSeconds == 10)
        }
    }

    @Test("None chosen is said so")
    func choosing() {
        var settings = CalendarSettings()
        #expect(!settings.hidesEveryCalendar)
        settings.showsAllCalendars = false
        #expect(settings.hidesEveryCalendar)
        settings.chosenCalendars = ["x"]
        #expect(!settings.hidesEveryCalendar)
    }
}
