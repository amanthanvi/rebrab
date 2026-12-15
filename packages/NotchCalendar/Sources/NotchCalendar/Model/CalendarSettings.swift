//
//  CalendarSettings.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI

/// The Calendar module's stored settings, by their key under the module's defaults namespace.
public enum CalendarSetting: String, CaseIterable, Sendable {
    /// Whether every calendar is shown (the default) or only the chosen ones.
    case showsAllCalendars
    /// The identifiers of the chosen calendars, as an array of strings.
    case chosenCalendars
    case showsCalendarColors
    case showsCurrentMeeting
    case showsMeetingProgress
    case warnsBeforeEvents
    case warningLeadMinutes
    /// How long the warning shows as a banner, in seconds (NS-SURF-026).
    case warningBannerSeconds
}

/// What the person chose. The defaults are what a person who changes nothing gets.
public struct CalendarSettings: Equatable, Sendable {
    public var showsAllCalendars = true
    public var chosenCalendars: Set<String> = []
    public var showsCalendarColors = true
    public var showsCurrentMeeting = true
    public var showsMeetingProgress = true
    public var warnsBeforeEvents = true
    public var warningLeadMinutes = MeetingWarning.defaultLead
    public var warningBannerSeconds = CalendarSettings.defaultWarningBannerSeconds

    /// Bartender's length for the calendar banner.
    public static let defaultWarningBannerSeconds: TimeInterval = 10

    public init() {}

    /// What the page says when nothing is listed because of the choice, not the calendar.
    public var hidesEveryCalendar: Bool {
        !showsAllCalendars && chosenCalendars.isEmpty
    }

    /// Reads each stored key, keeping the default for one that was never saved or is the wrong type.
    @MainActor
    public init(reading defaults: NotchDefaults) {
        self.init()
        showsAllCalendars = defaults.bool(forKey: CalendarSetting.showsAllCalendars.rawValue, default: true)
        if let stored = defaults.object(forKey: CalendarSetting.chosenCalendars.rawValue) as? [String] {
            chosenCalendars = Set(stored)
        }
        showsCalendarColors = defaults.bool(forKey: CalendarSetting.showsCalendarColors.rawValue, default: true)
        showsCurrentMeeting = defaults.bool(forKey: CalendarSetting.showsCurrentMeeting.rawValue, default: true)
        showsMeetingProgress = defaults.bool(forKey: CalendarSetting.showsMeetingProgress.rawValue, default: true)
        warnsBeforeEvents = defaults.bool(forKey: CalendarSetting.warnsBeforeEvents.rawValue, default: true)
        if let stored = defaults.object(forKey: CalendarSetting.warningLeadMinutes.rawValue) as? Int {
            warningLeadMinutes = MeetingWarning.validLead(stored)
        }
        warningBannerSeconds = NotchBannerDuration.valid(
            defaults.object(forKey: CalendarSetting.warningBannerSeconds.rawValue),
            fallback: Self.defaultWarningBannerSeconds
        )
    }

    /// Writes the chosen calendars, as the array it is stored as.
    @MainActor
    public func saveChosenCalendars(to defaults: NotchDefaults) {
        defaults.set(chosenCalendars.sorted(), forKey: CalendarSetting.chosenCalendars.rawValue)
    }
}
