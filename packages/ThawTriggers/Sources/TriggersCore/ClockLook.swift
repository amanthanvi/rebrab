//
//  ClockLook.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation

/// Searches for the next moment the clock alone changes what a trigger's condition says, and knows how long the answer holds,
/// so a reading doesn't search every trigger again.
///
/// The answer is the first change after the search, so it stays the first until it passes, unless the clock goes back to before
/// the search or the calendar changes. The owner searches again itself when the triggers change. The answer also ends with the
/// day: the search counts whole days on from its own time of day, and where the clocks skip the last hour before midnight, as
/// in Greenland, one made in that hour the evening before misses the next day.
struct ClockLook {
    /// Finds one condition's next change. A test counts the searches through it.
    var find: (Condition, Date, Calendar) -> Date? = { $0.nextClockChange(after: $1, calendar: $2) }
    private var last: (calendar: Calendar, searched: Date, expires: Date)?

    mutating func search(_ triggers: [Trigger], in environment: TriggerEnvironment) -> Date? {
        let now = environment.now, calendar = environment.calendar
        let next = triggers.compactMap { find($0.condition, now, calendar) }.min()
        // With no end to the day, the answer ends at once and the next reading searches again.
        let endOfDay = calendar.dateInterval(of: .day, for: now)?.end ?? now
        last = (calendar, now, min(next ?? endOfDay, endOfDay))
        return next
    }

    func stillHolds(in environment: TriggerEnvironment) -> Bool {
        guard let last else { return false }
        return last.searched <= environment.now && environment.now < last.expires && last.calendar == environment.calendar
    }

    mutating func forget() {
        last = nil
    }
}
