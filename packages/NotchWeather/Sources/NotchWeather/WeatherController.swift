//
//  WeatherController.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import NotchCoreUI
import Observation

/// What Weather knows and does (S5): the place, its report, the refresh timer, the forecast-based alerts and the ear.
///
/// It asks for nothing until it is started, and requests only through the data source, which makes none while Rebrab's network
/// switch is off. One timer sets the next refresh (30 minutes, or a backoff after a failure), and a wake, a change of place or
/// the network switch coming on refresh at once, so nothing loops. After a failure, the Mac getting a network back makes one read
/// ahead of that timer (`WeatherEarlyRead`).
@MainActor
@Observable
public final class WeatherController {
    /// How long a good report stands before it is read again.
    nonisolated static let refreshInterval: TimeInterval = 30 * 60
    /// How old a report may be after a wake before it is read again.
    nonisolated static let wakeStaleness: TimeInterval = 10 * 60
    /// The shortest wait before a failed read is tried again, doubling up to the refresh interval.
    nonisolated static let retryFloor: TimeInterval = 5 * 60
    /// How long a person can press Refresh again.
    nonisolated static let manualRefreshSpacing: TimeInterval = 60
    /// The least time between two city searches.
    nonisolated static let searchSpacing: TimeInterval = 1
    /// How soon a read that failed right after a wake is tried once more.
    nonisolated static let wakeRetry: TimeInterval = 30
    /// How old a report may be and still be in the ear: after this the ear stops showing a forecast that isn't being kept current.
    nonisolated static let staleAfter: TimeInterval = 2 * 3600

    public internal(set) var settings = WeatherSettings()
    public internal(set) var status: WeatherStatus = .needsPlace
    /// The report for the place now showing, as last read.
    public internal(set) var report: WeatherReport?
    /// The alerts the banner is about, all of one reading together.
    public internal(set) var alerts: [WeatherAlert] = []
    var submittedSearch: WeatherCitySearch?
    public internal(set) var searchResults: [WeatherPlace] = []
    public internal(set) var searchState: WeatherSearchState = .idle
    public internal(set) var locationNotes: [WeatherSlot: WeatherLocationNote] = [:]

    /// The app supplies this only for an active module. No location, coordinates or
    /// time zone leave the module. The host checks its own notification preferences.
    @ObservationIgnored public var onForecastNotification: (@MainActor (String) -> Void)?

    @ObservationIgnored let services: WeatherServices
    @ObservationIgnored let saveSetting: @MainActor (WeatherSettings, WeatherSetting) -> Void
    /// One alert engine per place, so showing the other place and coming back doesn't repeat what was said.
    @ObservationIgnored var engines: [String: WeatherAlertEngine] = [:]
    @ObservationIgnored private var cancelTimer: (() -> Void)?
    @ObservationIgnored private var fetchTask: Task<Void, Never>?
    @ObservationIgnored var searchTask: Task<Void, Never>?
    @ObservationIgnored var locationTasks: [WeatherSlot: Task<Void, Never>] = [:]
    @ObservationIgnored private(set) var isRunning = false
    @ObservationIgnored private var hasConditions = false
    @ObservationIgnored private var failures = 0
    /// Whether the read now loading, or the last one made, was the Mac's first after a wake, which gets one quick retry if it
    /// fails. Set by each refresh for its own read.
    @ObservationIgnored private var readFromWake = false
    /// Whether the timer now set is a wake's read held back by the minute: it reads with the wake's mark.
    @ObservationIgnored private var timerFromWake = false
    /// Whether the timer now set is the early read the network's return makes.
    @ObservationIgnored private(set) var timerIsEarly = false
    /// When the timer now set reads, nil when none is. The continuous clock's time, which the timer sleeps on.
    @ObservationIgnored private(set) var timerDue: ContinuousClock.Instant?
    /// Listens for the network's return, only between a failed read and the next report.
    @ObservationIgnored var earlyRead = WeatherEarlyRead()
    /// When a search request last went out: searches are at least `searchSpacing` apart.
    @ObservationIgnored var lastSearchAt: Date?
    @ObservationIgnored var reports: [String: WeatherReport] = [:]
    /// When a request was last made, failed ones included: the spacing of a minute counts from it, whatever the date is set to.
    @ObservationIgnored private(set) var lastRequestAt: ContinuousClock.Instant?
    /// How many timers were set, and the delay of the one now set (nil when none is), for tests.
    @ObservationIgnored private(set) var timersSet = 0
    @ObservationIgnored private(set) var timerDelay: TimeInterval?

    init(
        services: WeatherServices,
        settings: WeatherSettings = WeatherSettings(),
        save: @escaping @MainActor (WeatherSettings, WeatherSetting) -> Void = { _, _ in /* Tests keep nothing. */ }
    ) {
        self.services = services
        self.settings = settings
        saveSetting = save
    }

    // MARK: Running

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        refresh()
    }

    public func stop() {
        isRunning = false
        cancelTimerNow()
        fetchTask?.cancel()
        resetSearch()
        locationTasks.values.forEach { $0.cancel() }
        fetchTask = nil
        locationTasks.removeAll()
        endConditionsAndListening()
        endAlerts()
    }

    func endAlerts() {
        guard !alerts.isEmpty else { return }
        alerts = []
        services.end(WeatherActivity.alert)
    }

    func endConditions() {
        guard hasConditions else { return }
        hasConditions = false
        services.end(WeatherActivity.conditions)
    }

    /// Reads the place again now, or says why it can't be: no place, Location off for "My location", or the network switch is off.
    /// Nothing is requested in any of those cases.
    /// `fromWake` marks the read this call starts as the Mac's first after waking: if it fails it is tried again soon, before
    /// the backoff applies. The mark belongs to that read alone and is dropped by whatever refreshes next, request or not.
    func refresh(fromWake: Bool = false) {
        guard isRunning else { return }
        readFromWake = fromWake
        fetchTask?.cancel()
        fetchTask = nil
        cancelTimerNow()
        endConditionsIfStale()
        guard let place = settings.activePlace else {
            report = nil
            status = .needsPlace
            endAlerts()
            endConditionsAndListening()
            return
        }
        if let blocked = reasonNotToRequest(for: place) {
            status = blocked
            endAlerts()
            endConditionsAndListening()
            return
        }
        status = .loading
        let now = services.clock()
        lastRequestAt = services.instant()
        earlyRead.requestWent()
        fetchTask = Task { @MainActor [weak self, source = services.source] in
            do {
                let report = try await source.forecast(for: place.coordinate, now: now)
                guard !Task.isCancelled else { return }
                self?.received(report, for: place)
            } catch is CancellationError {
                // Cancelled by a refresh, a place change or a stop: nothing to say. A cancellation nobody asked for is a failure.
                if !Task.isCancelled { self?.failed(.unreachable, for: place) }
            } catch let failure as WeatherFailure {
                guard !Task.isCancelled else { return }
                self?.failed(failure, for: place)
            } catch {
                guard !Task.isCancelled else { return }
                self?.failed(.unreachable, for: place)
            }
        }
    }

    /// Why nothing may be requested for the place now, or nil when something may. A stored current location is only a snapshot of
    /// where the Mac was: with Location off it isn't sent. The network switch off is the other reason.
    func reasonNotToRequest(for place: WeatherPlace) -> WeatherStatus? {
        if place.isCurrentLocation, services.permissionStatus(.location) != .granted { return .locationOff }
        return services.source.isAvailable ? nil : .networkOff
    }

    /// Reads again unless a request was made less than a minute ago, failed ones included. The Refresh button and a flip between
    /// Home and Away come through here, so neither can be pressed into a loop; what is waiting is read when the minute is up.
    func refreshRespectingSpacing(placeChanged: Bool = false, fromWake: Bool = false) {
        guard isRunning else { return }
        // Nothing to request (no place, Location off, the switch off): say so at once, whatever the spacing.
        guard let place = settings.activePlace, reasonNotToRequest(for: place) == nil else {
            refresh(fromWake: fromWake)
            return
        }
        let wait = spacingLeft
        guard wait > 0 else {
            refresh(fromWake: fromWake)
            return
        }
        endConditionsIfStale()
        // A request still loading for the same place finishes; a different place's is dropped.
        if !placeChanged, fetchTask != nil { return }
        fetchTask?.cancel()
        fetchTask = nil
        // The place now showing says what it has: its cached report, or that it is on its way. Not what the last place's read said.
        if placeChanged { status = report == nil ? .loading : .ready }
        // A wake's read held back by the minute keeps its mark, whoever asked for the wait.
        arm(wait, fromWake: fromWake || timerFromWake)
    }

    /// The Mac woke: a report older than ten minutes is read again, since the timer slept through its time, and so is one that
    /// failed, within a minute of the last request. Nothing is started while a request is already loading.
    public func didWake() {
        guard isRunning, settings.activePlace != nil else { return }
        // The network may not be back the moment the Mac wakes: the first read after it that fails is tried once more soon,
        // before the backoff applies. A read already loading is that read.
        failures = 0
        earlyRead.startOver()
        guard fetchTask == nil else {
            readFromWake = true
            return
        }
        if let report, services.clock().timeIntervalSince(report.fetchedAt) < Self.wakeStaleness, status == .ready { return }
        refreshRespectingSpacing(fromWake: true)
    }

    /// Rebrab's network switch may have changed: stop at once when it went off, and read again when it came on.
    public func networkSwitchMayHaveChanged() {
        guard isRunning else { return }
        let available = services.source.isAvailable
        if !available {
            fetchTask?.cancel()
            fetchTask = nil
            if submittedSearch != nil { resetSearch(failure: .networkOff) }
            cancelTimerNow()
            if settings.activePlace != nil { enterNetworkOff() }
        } else if available, status == .networkOff {
            refresh()
        }
    }

    /// The Refresh button: no more than once a minute, counted from the last request.
    public func refreshByRequest() {
        refreshRespectingSpacing()
    }

    private func enterNetworkOff() {
        status = .networkOff
        endAlerts()
        // A forecast with no way to keep it current isn't shown in the ear as if it were.
        endConditionsAndListening()
    }
}

// MARK: - Reports and activities

extension WeatherController {
    private func received(_ report: WeatherReport, for place: WeatherPlace) {
        guard isRunning, !Task.isCancelled, place == settings.activePlace else { return }
        fetchTask = nil
        failures = 0
        earlyRead.end(startingOver: true)
        reports[place.id] = report
        self.report = report
        status = .ready
        let now = services.clock()
        var engine = engines[place.id] ?? WeatherAlertEngine()
        let raised = engine.evaluate(report, now: now, policy: settings.alertPolicy)
        engines[place.id] = engine
        if !raised.isEmpty { raise(raised, now: now) }
        publishConditions(report)
        arm(Self.refreshInterval)
    }

    private func failed(_ failure: WeatherFailure, for place: WeatherPlace) {
        guard isRunning, place == settings.activePlace else { return }
        fetchTask = nil
        // The switch can go off while a read loads, and the read fail before the change is told.
        if failure == .networkOff || !services.source.isAvailable {
            enterNetworkOff()
            return
        }
        status = .failed(failure)
        services.log(.info, "refresh failed: \(failure)")
        endConditionsIfStale()
        listenForNetworkReturn()
        if readFromWake {
            arm(Self.wakeRetry)
            return
        }
        if armHeldRetry() { return }
        failures += 1
        arm(min(Self.retryFloor * pow(2, Double(failures - 1)), Self.refreshInterval))
    }

    /// The ear stops showing a forecast once it is two hours old, however the reads are going.
    private func endConditionsIfStale() {
        guard let report, services.clock().timeIntervalSince(report.fetchedAt) >= Self.staleAfter else { return }
        endConditions()
    }

    /// One banner for the reading, however many alerts it has.
    private func raise(_ raised: [WeatherAlert], now: Date) {
        alerts = raised
        if settings.postsForecastNotifications, let notify = onForecastNotification {
            let times = raised.sorted { $0.expectedAt < $1.expectedAt }.map { alert in
                "\(alert.code.title) · \(WeatherText.time(alert.expectedAt, in: .current))"
            }
            notify((times + [WeatherAlert.basis]).joined(separator: "\n"))
        }
        services.publish(Activity(
            id: services.activityID(WeatherActivity.alert),
            priority: 10,
            interruption: .active,
            lanes: [.overlay],
            createdAt: now,
            expiresAt: now.addingTimeInterval(settings.alertBannerSeconds)
        ))
    }

    func publishConditions(_ report: WeatherReport) {
        hasConditions = true
        services.publish(Activity(
            id: services.activityID(WeatherActivity.conditions),
            priority: 0,
            interruption: .passive,
            lanes: [.trailing, .center],
            createdAt: report.fetchedAt
        ))
    }

    func arm(_ requested: TimeInterval, fromWake: Bool = false, isEarly: Bool = false) {
        cancelTimerNow()
        timerFromWake = fromWake
        timerIsEarly = isEarly
        timerDue = services.instant().advanced(by: .seconds(requested))
        var delay = requested
        var endsEarOnly = false
        // While the ear shows the report, the timer also wakes up for the moment it goes stale; that wake only ends the ear.
        if hasConditions, let report {
            let untilStale = report.fetchedAt.addingTimeInterval(Self.staleAfter).timeIntervalSince(services.clock())
            if untilStale > 0, untilStale < requested {
                delay = untilStale
                endsEarOnly = true
            }
        }
        timersSet += 1
        timerDelay = delay
        let remaining = requested - delay
        cancelTimer = services.fireAfter(delay) { [weak self] in
            self?.timerDelay = nil
            self?.cancelTimer = nil
            if endsEarOnly {
                // No request: the schedule stays the one NETWORK.md states.
                self?.endConditions()
                self?.arm(remaining, fromWake: fromWake, isEarly: isEarly)
            } else {
                self?.refresh(fromWake: fromWake)
            }
        }
    }

    private func cancelTimerNow() {
        cancelTimer?()
        cancelTimer = nil
        timerDelay = nil
        timerDue = nil
        timerFromWake = false
        timerIsEarly = false
    }
}
