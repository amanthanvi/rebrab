//
//  CalendarAccess.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI

/// What the module can say about its access to Calendar (NS-CAL-011).
public enum CalendarAccessState: Equatable, Sendable {
    /// Full access: events can be read.
    case granted
    /// Not decided yet, such as just after the module was turned on and before the answer.
    case notAsked
    /// Declined, or write-only access, which returns no events.
    case denied
    /// A profile on this Mac prevents Calendar access: the person can't change it in System Settings.
    case restricted

    /// The state for what the app reports. Reading it never asks.
    public init(_ status: NotchPermissionStatus) {
        switch status {
        case .granted: self = .granted
        case .denied: self = .denied
        case .notAsked, .unknown: self = .notAsked
        }
    }

    /// What the tray page shows instead of events, nil when there is access.
    public var emptyState: CalendarEmptyState? {
        switch self {
        case .granted: nil
        case .notAsked: .waitingForAccess
        case .denied: .noAccess
        case .restricted: .managed
        }
    }
}

/// What the page says when it has no events to list.
public enum CalendarEmptyState: Equatable, Sendable {
    /// Access is granted and there is nothing coming up.
    case nothingComing
    /// Access hasn't been answered yet.
    case waitingForAccess
    /// Access was declined, or is write-only.
    case noAccess
    /// A profile on this Mac prevents access.
    case managed
    /// Access is granted, but every calendar is switched off.
    case noCalendarsChosen
    /// The calendars that were chosen no longer exist.
    case chosenCalendarsGone

    public var title: String {
        switch self {
        case .nothingComing: String(localized: "Nothing coming up")
        case .waitingForAccess: String(localized: "Waiting for access")
        case .noAccess: String(localized: "No access to Calendar")
        case .managed: String(localized: "Calendar access is managed")
        case .noCalendarsChosen: String(localized: "No calendars chosen")
        case .chosenCalendarsGone: String(localized: "The chosen calendars are gone")
        }
    }

    public var detail: String {
        switch self {
        case .nothingComing: String(localized: "Events in the next day show here.")
        case .waitingForAccess: String(localized: "Switching Calendar on asks for full access to your calendars, because write-only access returns no events. If the question from macOS isn't showing, ask again.")
        case .noAccess: String(localized: "Rebrab can't read your calendars. Turn on full access for Rebrab in System Settings. Write-only access isn't enough: it returns no events.")
        case .managed: String(localized: "A profile on this Mac prevents Rebrab from reading your calendars, so System Settings can't change it. Ask whoever manages this Mac.")
        case .noCalendarsChosen: String(localized: "Choose at least one calendar in Calendar's settings.")
        case .chosenCalendarsGone: String(localized: "None of the calendars you chose exists any more. Choose others in Calendar's settings, or show every calendar.")
        }
    }

    /// Whether the page offers a button to System Settings.
    public var offersSystemSettings: Bool {
        self == .noAccess
    }

    /// Whether the page offers a button that asks for access again.
    public var offersAsk: Bool {
        self == .waitingForAccess
    }
}
