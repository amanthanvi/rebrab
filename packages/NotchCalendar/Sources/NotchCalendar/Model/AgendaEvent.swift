//
//  AgendaEvent.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// A calendar's colour as it is drawn: three components in 0...1.
public struct CalendarColor: Equatable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}

/// A calendar the person can choose to show.
public struct CalendarInfo: Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var title: String
    /// The account it belongs to, such as iCloud or Google, so two calendars called "Work" can be told apart.
    public var account: String
    public var color: CalendarColor?

    public init(id: String, title: String, account: String = "", color: CalendarColor? = nil) {
        self.id = id
        self.title = title
        self.account = account
        self.color = color
    }
}

/// One event as the agenda uses it: only what is drawn or decided on. Notes and the location are read to find a
/// Join link and then dropped, so nothing the person wrote stays in memory longer than the read.
public struct AgendaEvent: Equatable, Hashable, Identifiable, Sendable {
    /// The event's identifier and its start, so each occurrence of a repeating event is its own.
    public var id: String
    public var calendarID: String
    public var title: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    public var color: CalendarColor?
    /// A validated link from the Join list, found in the event's URL, location or notes.
    public var joinLink: CalendarJoinURL?

    public init(
        id: String,
        calendarID: String,
        title: String,
        start: Date,
        end: Date,
        isAllDay: Bool = false,
        color: CalendarColor? = nil,
        joinLink: CalendarJoinURL? = nil
    ) {
        self.id = id
        self.calendarID = calendarID
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.color = color
        self.joinLink = joinLink
    }

    public var duration: TimeInterval {
        max(end.timeIntervalSince(start), 0)
    }
}
