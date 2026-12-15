//
//  CalendarController.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI
import Observation

/// What Calendar knows and does (S6): the events in a window around now, the meeting in progress, the warning banner and
/// the single timer for the next boundary. It follows `EKEventStoreChanged` and never polls. Access is asked for once,
/// when the module is switched on, and events are read only once it is granted.
@MainActor
@Observable
public final class CalendarController {
    /// How often the window is read again when no boundary comes sooner: it slides with the clock.
    nonisolated static let refreshInterval: TimeInterval = 6 * 3600

    public private(set) var access: CalendarAccessState = .notAsked
    public private(set) var calendars: [CalendarInfo] = []
    /// The events in the window, in the chosen calendars.
    public private(set) var events: [AgendaEvent] = []
    public private(set) var settings = CalendarSettings()
    /// Which stop the scrub is at, in minutes from now.
    public var scrubMinutes = 0
    /// The id of the event the warning is about, from the warning until it starts. The event itself is looked up by this id
    /// in the events as last read, so a meeting that was cancelled or moved ends its warning, and a Join link added later shows.
    public private(set) var warningEventID: String?
    /// Whether the person was asked for access and the answer is still pending.
    public private(set) var isAsking = false

    @ObservationIgnored private let services: CalendarServices
    @ObservationIgnored private let saveSettings: @MainActor (CalendarSettings, CalendarSetting) -> Void
    @ObservationIgnored private var warned: Set<String> = []
    /// When the banner stops showing, nil when it isn't.
    @ObservationIgnored private var bannerUntil: Date?
    /// When the window was last read: the six-hourly re-read counts from it, not from the last recalculation.
    @ObservationIgnored public private(set) var lastReadAt: Date?
    @ObservationIgnored private var cancelTimer: (() -> Void)?
    @ObservationIgnored private var stopObserving: (() -> Void)?
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var requestTask: Task<Void, Never>?
    @ObservationIgnored private var readTask: Task<Void, Never>?
    @ObservationIgnored private var storeRevision: UInt64 = 0
    @ObservationIgnored private var appliedStoreRevision: UInt64?
    /// How many times the window was read, for tests.
    @ObservationIgnored public private(set) var reads = 0
    /// When the timer is set for, nil when none is.
    @ObservationIgnored public private(set) var timerDate: Date?

    public init(
        services: CalendarServices,
        settings: CalendarSettings = CalendarSettings(),
        save: @escaping @MainActor (CalendarSettings, CalendarSetting) -> Void = { _, _ in /* Tests keep nothing. */ }
    ) {
        self.services = services
        self.settings = settings
        saveSettings = save
    }

    /// The event the warning is about, as the last read has it, nil once it is gone from the events.
    public var warnedEvent: AgendaEvent? {
        warningEventID.flatMap { id in events.first { $0.id == id } }
    }

    // MARK: Lifecycle

    /// Starts when the module is switched on: reads the access without asking, asks once, only the first time the module was
    /// ever switched on, and reads events when it is granted. When the status is undecided but the question was asked before
    /// (a start at launch), it waits and the page offers Ask.
    public func start() {
        guard !isRunning else { return }
        isRunning = true
        access = currentAccess()
        // The first start of the module is the person switching it on, whatever the status is then. It is recorded now, so a
        // later start that finds the status undecided (a profile lifted, a reset) is a launch, not a switch-on, and asks nothing.
        let isFirstStart = !services.hasAskedForAccess()
        if isFirstStart { services.recordAskedForAccess() }
        switch access {
        case .granted:
            beginReading()
        case .notAsked:
            if isFirstStart {
                askForAccess()
            } else {
                services.log(.notice, "access not decided; waiting for the person to ask")
            }
        case .denied, .restricted:
            services.log(.notice, "no access to Calendar")
        }
    }

    public func stop() {
        isRunning = false
        requestTask?.cancel()
        invalidateStoreSnapshot()
        requestTask = nil
        readTask = nil
        isAsking = false
        cancelTimer?()
        cancelTimer = nil
        timerDate = nil
        stopObserving?()
        stopObserving = nil
        services.end(CalendarActivity.meeting)
        services.end(CalendarActivity.warning)
        services.end(CalendarActivity.countdown)
        events = []
        warningEventID = nil
        bannerUntil = nil
        warned = []
    }

    /// Asks for full access: the first time the module is switched on, and when the person presses Ask. Does nothing unless the
    /// status is undecided, since macOS never asks twice about a decided one.
    public func askForAccess() {
        guard isRunning, access == .notAsked, !isAsking else { return }
        isAsking = true
        requestTask?.cancel()
        requestTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let granted = await services.requestPermission(.calendars)
            guard isRunning else { return }
            isAsking = false
            access = granted ? .granted : currentAccess()
            if access == .granted { beginReading() }
            services.log(.notice, "access answered: \(access)")
        }
    }

    /// The access as the app reports it now, which never asks. A profile that prevents it reads as restricted.
    private func currentAccess() -> CalendarAccessState {
        let state = CalendarAccessState(services.permissionStatus(.calendars))
        return state == .denied && services.source.isRestricted() ? .restricted : state
    }

    /// The person may have changed the access in System Settings since it was last read. A revocation clears everything shown at
    /// once, and a late Allow starts reading. Called on every reconcile, reload, store change and wake, and when the page shows.
    @discardableResult
    public func refreshAccess() -> Bool {
        guard isRunning else { return false }
        let state = currentAccess()
        if state != access {
            access = state
            if state == .granted { beginReading() } else { clearEvents() }
        }
        return access == .granted
    }

    /// The Mac woke, or its clock or time zone changed: what the timer was set for may not be true now.
    public func didWake() {
        guard refreshAccess() else { return }
        reload()
    }

    private func beginReading() {
        if stopObserving == nil {
            stopObserving = services.source.observeChanges(
                invalidate: { [weak self] in self?.invalidateStoreSnapshot() },
                reload: { [weak self] in self?.reload() }
            )
        }
        reload()
    }

    private func invalidateStoreSnapshot() {
        storeRevision &+= 1
        readTask?.cancel()
    }

    private func clearEvents() {
        invalidateStoreSnapshot()
        events = []
        calendars = []
        stopObserving?()
        stopObserving = nil
        cancelTimer?()
        cancelTimer = nil
        timerDate = nil
        endWarning()
        services.end(CalendarActivity.meeting)
    }

    // MARK: Reading

    /// Reads the window again: when the module starts, when the store says it changed, and when the window has slid.
    public func reload() {
        guard isRunning, refreshAccess() else { return }
        readTask?.cancel()
        readTask = Task { @MainActor [weak self] in
            await self?.read()
        }
    }

    /// Reads the window and applies it; for tests, which await it.
    public func read() async {
        guard isRunning, refreshAccess() else { return }
        guard !Task.isCancelled else { return }
        let revision = storeRevision
        reads += 1
        lastReadAt = services.clock()
        calendars = services.source.calendars()
        if settings.hidesEveryCalendar {
            events = []
        } else {
            let window = AgendaScrub.fetchWindow(now: services.clock())
            let chosen = settings.showsAllCalendars ? nil : settings.chosenCalendars
            let read = await services.source.events(in: window, calendarIDs: chosen)
            guard !Task.isCancelled, revision == storeRevision, refreshAccess() else { return }
            events = read.filter { includesCalendar($0.calendarID) }
                .sorted { ($0.start, $0.id) < ($1.start, $1.id) }
        }
        appliedStoreRevision = revision
        reconcile()
    }

    // MARK: What is shown, and when

    /// Publishes or ends the ear, banner and countdown activities for the time now, and sets the one timer for the next
    /// boundary. The access is read first: a revocation clears what is shown and sets no timer.
    public func reconcile() {
        guard isRunning, refreshAccess() else { return }
        let now = services.clock()
        let moment = Agenda.moment(of: events, at: now)
        if settings.showsCurrentMeeting, let headline = moment.headline {
            services.publish(Activity(
                id: services.activityID(CalendarActivity.meeting),
                priority: 0,
                interruption: .passive,
                lanes: [.trailing, .center],
                createdAt: headline.start,
                expiresAt: headline.end
            ))
        } else {
            services.end(CalendarActivity.meeting)
        }
        reconcileWarning(now: now)
        // A warned id that is gone from the events can't come back as the same warning.
        warned.formIntersection(Set(events.map(\.id)))
        armTimer(now: now)
    }

    private func armTimer(now: Date) {
        cancelTimer?()
        cancelTimer = nil
        var boundary = MeetingWarning.nextBoundary(
            events: events, now: now, lead: settings.warningLeadMinutes, warns: settings.warnsBeforeEvents
        )
        if let until = bannerUntil, until > now { boundary = min(boundary ?? until, until) }
        // The window slides with the clock, so it is read again six hours after it was last read, even with nothing ahead.
        let refreshAt = max((lastReadAt ?? now).addingTimeInterval(Self.refreshInterval), now)
        let next = min(boundary ?? refreshAt, refreshAt)
        timerDate = next
        let isRefresh = next == refreshAt && boundary.map { $0 > refreshAt } ?? true
        cancelTimer = services.fireAt(next) { [weak self] in
            guard let self else { return }
            if isRefresh { reload() } else { reconcile() }
        }
    }

    // MARK: The person's choices

    /// Applies one change to the settings, keeps it, and applies what follows from it.
    public func update(_ setting: CalendarSetting, _ change: (inout CalendarSettings) -> Void) {
        let before = settings
        change(&settings)
        guard settings != before else { return }
        saveSettings(settings, setting)
        switch setting {
        case .showsAllCalendars, .chosenCalendars:
            events.removeAll { !includesCalendar($0.calendarID) }
            reconcile()
            reload()
        case .showsCurrentMeeting, .warnsBeforeEvents, .warningLeadMinutes:
            if !settings.warnsBeforeEvents { endWarning() }
            // A warning that was already given for an event isn't given again because the lead changed.
            reconcile()
        case .showsCalendarColors, .showsMeetingProgress:
            break
        case .warningBannerSeconds:
            // The next warning's banner takes the new length; one showing keeps its own.
            break
        }
    }

    // MARK: Join

    private func includesCalendar(_ id: String) -> Bool {
        settings.showsAllCalendars || settings.chosenCalendars.contains(id)
    }

    /// Opens the link the person saw if the current occurrence still has that link.
    @discardableResult
    public func join(_ event: AgendaEvent) -> Bool {
        guard refreshAccess(), includesCalendar(event.calendarID), appliedStoreRevision == storeRevision,
              let current = events.first(where: { $0.id == event.id && $0.calendarID == event.calendarID }),
              current.end > services.clock(), current.shape() != .allDay,
              let link = current.joinLink, event.joinLink?.url == link.url,
              let checked = CalendarJoinURL(link.url) else { return false }
        services.openLink(checked.url)
        return true
    }

    public func openSystemSettings() {
        services.openSystemSettings()
    }

    // MARK: What the views read

    /// The events to list, from a little before now until the end of the window.
    public func listed(at now: Date) -> [AgendaEvent] {
        Agenda.listed(events, from: now.addingTimeInterval(-900), until: now.addingTimeInterval(24 * 3600))
    }

    /// What the page says instead of events, if anything.
    public func emptyState(at now: Date) -> CalendarEmptyState? {
        if let state = access.emptyState { return state }
        if settings.hidesEveryCalendar { return .noCalendarsChosen }
        // Chosen calendars that no longer exist are a different thing from nothing coming up.
        if !settings.showsAllCalendars, !calendars.isEmpty, !calendars.contains(where: { settings.chosenCalendars.contains($0.id) }) {
            return .chosenCalendarsGone
        }
        return listed(at: now).isEmpty ? .nothingComing : nil
    }
}

// MARK: - The warning

extension CalendarController {
    /// The warning is about one event, found again by its id in the events just read: when it is gone (cancelled, moved to
    /// another time, declined, its calendar switched off) or has started, the warning ends. For its first few seconds it is a
    /// banner; until the event starts it is a countdown in the trailing ear.
    private func reconcileWarning(now: Date) {
        if let id = warningEventID {
            if let event = events.first(where: { $0.id == id }), settings.warnsBeforeEvents, warningApplies(to: event, now: now) {
                if let until = bannerUntil, now >= until {
                    bannerUntil = nil
                    services.end(CalendarActivity.warning)
                }
            } else {
                endWarning()
            }
        }
        guard warningEventID == nil, settings.warnsBeforeEvents,
              let due = MeetingWarning.due(events: events, now: now, lead: settings.warningLeadMinutes, warned: warned)
        else { return }
        warned.insert(due.id)
        warningEventID = due.id
        // As a banner for the chosen length, then the countdown in the ear.
        let until = now.addingTimeInterval(settings.warningBannerSeconds)
        bannerUntil = until
        services.publish(Activity(
            id: services.activityID(CalendarActivity.warning),
            priority: 10,
            interruption: .active,
            lanes: [.overlay],
            createdAt: now,
            expiresAt: min(until, due.start)
        ))
        services.publish(Activity(
            id: services.activityID(CalendarActivity.countdown),
            priority: 5,
            interruption: .passive,
            lanes: [.trailing, .center],
            createdAt: now,
            expiresAt: due.start
        ))
    }

    /// Whether the warning for the event is still on: its time hasn't come, and it has begun.
    private func warningApplies(to event: AgendaEvent, now: Date) -> Bool {
        guard let begins = MeetingWarning.begins(for: event, lead: settings.warningLeadMinutes) else { return false }
        return begins <= now && now < event.start
    }

    private func endWarning() {
        guard warningEventID != nil || bannerUntil != nil else { return }
        warningEventID = nil
        bannerUntil = nil
        services.end(CalendarActivity.warning)
        services.end(CalendarActivity.countdown)
    }
}
