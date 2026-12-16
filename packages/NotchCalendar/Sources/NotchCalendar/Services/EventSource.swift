//
//  EventSource.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import EventKit
import Foundation

/// Where the agenda's events come from, so tests can stand in for EventKit. Reading is only done once access is granted:
/// nothing here asks for it.
@MainActor
public protocol CalendarEventSource: AnyObject {
    /// The calendars that hold events.
    func calendars() -> [CalendarInfo]
    /// The events that overlap the window, in the chosen calendars or all of them when `calendarIDs` is nil.
    func events(in window: DateInterval, calendarIDs: Set<String>?) async -> [AgendaEvent]
    /// Invalidates the snapshot on each store notification, then reloads once the burst has settled.
    /// The returned closure stops observation and cancels a pending reload.
    func observeChanges(
        invalidate: @escaping @MainActor () -> Void,
        reload: @escaping @MainActor () -> Void
    ) -> () -> Void
    /// Whether a profile on this Mac prevents Calendar access, rather than the person having declined it. Never asks.
    func isRestricted() -> Bool
}

/// EventKit behind `CalendarEventSource`. The store is made on first use, after access was granted, and events are read off
/// the main thread. Notes, locations and attendees are read to find a Join link and to hide a declined event, and nothing
/// of them is kept.
@MainActor
public final class EventKitSource: CalendarEventSource {
    /// How long a burst of store changes is gathered before the reload runs.
    static let changeDebounce: Duration = .milliseconds(500)

    private var store: EKEventStore?
    /// Every read runs on this one queue, one after another, so two reads never run at once.
    private let readQueue = DispatchQueue(label: "app.rebrab.calendar.read", qos: .utility)

    public init() {}

    private func eventStore() -> EKEventStore {
        if let store { return store }
        let made = EKEventStore()
        store = made
        return made
    }

    public func isRestricted() -> Bool {
        EKEventStore.authorizationStatus(for: .event) == .restricted
    }

    public func calendars() -> [CalendarInfo] {
        eventStore().calendars(for: .event)
            .map { CalendarInfo(id: $0.calendarIdentifier, title: $0.title, account: Self.account(of: $0), color: Self.color(of: $0)) }
            .sorted { ($0.account, $0.title, $0.id) < ($1.account, $1.title, $1.id) }
    }

    public func events(in window: DateInterval, calendarIDs: Set<String>?) async -> [AgendaEvent] {
        let store = eventStore()
        let chosen = store.calendars(for: .event).filter { calendarIDs?.contains($0.calendarIdentifier) ?? true }
        guard !chosen.isEmpty else { return [] }
        let predicate = store.predicateForEvents(withStart: window.start, end: window.end, calendars: chosen)
        // EKEvent isn't Sendable and the read can take a moment, so the events are read and mapped on the one queue; only the
        // mapped, Sendable values leave it. EventKit lets a store be used from several threads, and the calendars and the
        // predicate were made here on the main actor before the read. A read that was cancelled before its turn comes is dropped
        // without running.
        nonisolated(unsafe) let readStore = store
        nonisolated(unsafe) let readPredicate = predicate
        let cancelled = ReadCancellation()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<[AgendaEvent], Never>) in
                readQueue.async {
                    guard !cancelled.isCancelled else {
                        continuation.resume(returning: [])
                        return
                    }
                    let mapped = readStore.events(matching: readPredicate).compactMap(Self.agendaEvent(from:))
                    continuation.resume(returning: mapped)
                }
            }
        } onCancel: {
            cancelled.cancel()
        }
    }

    public func observeChanges(
        invalidate: @escaping @MainActor () -> Void,
        reload: @escaping @MainActor () -> Void
    ) -> () -> Void {
        let debounce = DebouncedHandler(delay: Self.changeDebounce, handler: reload)
        let observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: eventStore(), queue: .main) { _ in
            MainActor.assumeIsolated {
                invalidate()
                debounce.fire()
            }
        }
        return { [weak self] in
            NotificationCenter.default.removeObserver(observer)
            MainActor.assumeIsolated {
                debounce.cancel()
                // Observation stops when access goes (or the module does): the store is let go, so a re-grant builds a fresh one.
                self?.store = nil
            }
        }
    }

    // MARK: Mapping

    nonisolated static func agendaEvent(from event: EKEvent) -> AgendaEvent? {
        guard event.status != .canceled, let start = event.startDate, let end = event.endDate else { return nil }
        // An event the person declined isn't one they are going to.
        if event.attendees?.first(where: \.isCurrentUser)?.participantStatus == .declined { return nil }
        let identifier = event.eventIdentifier ?? event.calendarItemIdentifier
        return AgendaEvent(
            id: "\(identifier)|\(start.timeIntervalSinceReferenceDate)",
            calendarID: event.calendar?.calendarIdentifier ?? "",
            title: event.title?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? String(localized: "Untitled"),
            start: start,
            end: end,
            isAllDay: event.isAllDay,
            color: event.calendar.flatMap { color(of: $0) },
            joinLink: JoinLinkExtractor.link(url: event.url, location: event.location, notes: event.notes)
        )
    }

    nonisolated static func color(of calendar: EKCalendar) -> CalendarColor? {
        guard let cgColor = calendar.cgColor, let color = NSColor(cgColor: cgColor)?.usingColorSpace(.sRGB) else { return nil }
        return CalendarColor(red: Double(color.redComponent), green: Double(color.greenComponent), blue: Double(color.blueComponent))
    }

    /// The account a calendar belongs to, as its source names itself ("iCloud", "Google"), so two calendars called "Work" can be
    /// told apart. A calendar with no source, or a source with no title, has none.
    nonisolated static func account(of calendar: EKCalendar) -> String {
        calendar.source?.title ?? ""
    }
}

/// Set from a task's cancellation handler and read on the read queue, so a read that was cancelled while it waited its turn
/// doesn't run.
private final class ReadCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}

/// Runs a handler once after a short quiet, however many times it was asked in the meantime: a calendar sync sends a burst of
/// store changes, and one read after it is all that is needed.
@MainActor
final class DebouncedHandler {
    private let delay: Duration
    private let handler: @MainActor () -> Void
    private var task: Task<Void, Never>?

    init(delay: Duration, handler: @escaping @MainActor () -> Void) {
        self.delay = delay
        self.handler = handler
    }

    func fire() {
        task?.cancel()
        task = Task { @MainActor [delay, handler] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            handler()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
