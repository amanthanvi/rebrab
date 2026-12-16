//
//  CalendarModule.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import NotchCoreUI
import SwiftUI

/// The Calendar module (S6): upcoming events from EventKit with full access, the meeting in progress, a warning banner
/// before each event and validated https Join links (ADR 0016 §3).
///
/// Full access is asked for once, when the module is switched on, and events are read only after it is granted:
/// write-only access returns no events. Creating the module reads nothing and asks for nothing. The module follows
/// `EKEventStoreChanged` and sets one timer, for the next boundary, so nothing polls.
@MainActor
public final class CalendarModule: NotchModule {
    public static let moduleID: ModuleID = "calendar"
    public let permissions: [NotchPermission] = [.calendars]

    /// Set at the module's first start, which is the person switching it on, so only that first start asks by itself.
    static let askedKey = "askedForAccess"

    /// Calendar's page in System Settings › Privacy & Security.
    static let calendarSettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")

    private let makeSource: @MainActor () -> any CalendarEventSource
    private let openLink: @MainActor (URL) -> Void
    private let openSettings: @MainActor () -> Void
    private var context: NotchModuleContext?
    private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []

    /// What Calendar knows, nil while the module is off.
    public private(set) var controller: CalendarController?

    /// A module that reads EventKit and opens links with `NSWorkspace`.
    public convenience init() {
        self.init(
            source: { EventKitSource() },
            openLink: { NSWorkspace.shared.open($0) },
            openSystemSettings: { Self.calendarSettingsURL.map { _ = NSWorkspace.shared.open($0) } }
        )
    }

    /// A module over stand-ins for the event source and for opening, for tests.
    public init(
        source: @escaping @MainActor () -> any CalendarEventSource,
        openLink: @escaping @MainActor (URL) -> Void,
        openSystemSettings: @escaping @MainActor () -> Void
    ) {
        makeSource = source
        self.openLink = openLink
        openSettings = openSystemSettings
    }

    public func start(context: NotchModuleContext) throws {
        self.context = context
        let services = CalendarServices(
            source: makeSource(),
            permissionStatus: { context.permissionStatus($0) },
            requestPermission: { await context.requestPermission($0) },
            publish: { context.publish($0) },
            end: { context.end(key: $0) },
            activityID: { context.activityID($0) },
            clock: { context.now },
            openLink: openLink,
            openSystemSettings: openSettings,
            hasAskedForAccess: { context.defaults.bool(forKey: Self.askedKey) },
            recordAskedForAccess: { context.defaults.set(true, forKey: Self.askedKey) },
            log: { context.log($0, $1) }
        )
        let defaults = context.defaults
        let controller = CalendarController(services: services, settings: CalendarSettings(reading: defaults)) { settings, setting in
            Self.save(setting, from: settings, to: defaults)
        }
        self.controller = controller
        observe()
        controller.start()
        context.log(.notice, "started")
    }

    public func stop() {
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
        controller?.stop()
        controller = nil
        context = nil
    }

    /// Stores one setting: only the key that changed, so the others keep following their defaults.
    static func save(_ setting: CalendarSetting, from settings: CalendarSettings, to defaults: NotchDefaults) {
        let key = setting.rawValue
        switch setting {
        case .showsAllCalendars: defaults.set(settings.showsAllCalendars, forKey: key)
        case .chosenCalendars: settings.saveChosenCalendars(to: defaults)
        case .showsCalendarColors: defaults.set(settings.showsCalendarColors, forKey: key)
        case .showsCurrentMeeting: defaults.set(settings.showsCurrentMeeting, forKey: key)
        case .showsMeetingProgress: defaults.set(settings.showsMeetingProgress, forKey: key)
        case .warnsBeforeEvents: defaults.set(settings.warnsBeforeEvents, forKey: key)
        case .warningLeadMinutes: defaults.set(settings.warningLeadMinutes, forKey: key)
        case .warningBannerSeconds: defaults.set(settings.warningBannerSeconds, forKey: key)
        }
    }

    // MARK: Views

    public func compactView(for activity: ActivityID, lane _: ActivityLane) -> AnyView? {
        guard activity.module == id else { return nil }
        switch activity.key {
        case CalendarActivity.meeting:
            guard let controller else { return nil }
            return AnyView(CalendarCompactView(controller: controller))
        case CalendarActivity.countdown:
            guard let controller else { return nil }
            return AnyView(CalendarCountdownView(controller: controller))
        case CalendarActivity.demo:
            // The suite's Debug demo activity (-RebrabNotchDemoActivity calendar).
            return AnyView(Image(systemName: "calendar").foregroundStyle(.white))
        default:
            return nil
        }
    }

    public func bannerView(for activity: ActivityID) -> AnyView? {
        guard activity.module == id, activity.key == CalendarActivity.warning, let controller else { return nil }
        return AnyView(CalendarBannerView(controller: controller))
    }

    /// The preview while the pointer rests on the ear (NS-SURF-018): the meeting, or the event
    /// counted down to, and when it runs, drawn as the widget is with its calendar's colour.
    public func previewView(for activity: ActivityID) -> AnyView? {
        let keys = [CalendarActivity.meeting, CalendarActivity.countdown, CalendarActivity.demo]
        guard activity.module == id, keys.contains(activity.key), let controller else { return nil }
        return AnyView(CalendarWidget(controller: controller, style: CalendarModule.previewStyle))
    }

    /// The preview's look: the colour wash and the time, without Join, since a preview takes no
    /// clicks of its own (a click opens the tray).
    static let previewStyle = NotchTrayWidgetStyle(showsGradient: true, showsSimpleTitle: false, showsControls: false)

    /// The calendar widget for a side of the tray's Widgets page.
    public var trayWidgets: [NotchTrayWidget] {
        guard let controller else { return [] }
        let calendar = NotchTrayWidget(key: CalendarModule.calendarWidget, title: String(localized: "Calendar"), systemImage: "calendar") { style in
            AnyView(CalendarWidget(controller: controller, style: style))
        }
        return [calendar]
    }

    /// What a profile's notch part may carry: how Calendar shows events, never which calendars
    /// (their identifiers are this Mac's) or any event.
    public static var profileKeys: [String] {
        [
            CalendarSetting.showsCalendarColors, .showsCurrentMeeting, .showsMeetingProgress,
            .warnsBeforeEvents, .warningLeadMinutes, .warningBannerSeconds,
        ].map(\.rawValue)
    }

    /// The widget's key, as stored in the user's choice.
    public static let calendarWidget = "calendar"

    public var trayPage: NotchTrayPage? {
        guard let controller else { return nil }
        return NotchTrayPage(id: id, title: String(localized: "Calendar"), systemImage: "calendar") {
            AnyView(CalendarTrayView(controller: controller))
        }
    }

    public func settingsView() -> AnyView? {
        guard let controller else { return nil }
        return AnyView(CalendarSettingsView(controller: controller))
    }

    // MARK: Waking and the clock

    /// A sleeping Mac's one timer has passed its time, and the day may have changed; so may the clock or the time zone, which
    /// move every event's time on the page. Each reads the access again, which never asks, and reads the window again.
    private func observe() {
        let workspace = NSWorkspace.shared.notificationCenter
        let center = NotificationCenter.default
        let names: [(NotificationCenter, Notification.Name)] = [
            (workspace, NSWorkspace.didWakeNotification),
            (center, .NSSystemClockDidChange),
            (center, .NSSystemTimeZoneDidChange),
            (center, .NSCalendarDayChanged),
        ]
        observers = names.map { center, name in
            (center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.controller?.didWake() }
            })
        }
        // Coming to the front is when the person has just been in System Settings: a late Allow, or a revocation, is seen now.
        observers.append((center, center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.controller?.refreshAccess() }
        }))
    }
}
