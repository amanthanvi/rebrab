//
//  CalendarControllerTests.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
@testable import NotchCalendar
import NotchCoreUI
import Testing

let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

/// Waits, a few seconds at most, for what a task will make true.
@MainActor
func until(_ condition: () -> Bool) async {
    for _ in 0 ..< 500 where !condition() { await Task.yield(); try? await Task.sleep(for: .milliseconds(2)) }
}

func makeEvent(
    _ id: String,
    _ startMinutes: Double,
    _ endMinutes: Double,
    allDay: Bool = false,
    calendar: String = "c",
    join: String? = nil
) -> AgendaEvent {
    AgendaEvent(
        id: id, calendarID: calendar, title: id, start: t0.addingTimeInterval(startMinutes * 60), end: t0.addingTimeInterval(endMinutes * 60),
        isAllDay: allDay, joinLink: join.flatMap { URL(string: $0) }.flatMap(CalendarJoinURL.init)
    )
}

@MainActor
final class FakeSource: CalendarEventSource {
    var calendarList = [CalendarInfo(id: "c", title: "Work"), CalendarInfo(id: "d", title: "Home")]
    var eventList: [AgendaEvent] = []
    var restricted = false
    private(set) var windows: [DateInterval] = []
    private(set) var requestedCalendars: [Set<String>?] = []
    private(set) var observing = 0
    private var invalidate: (@MainActor () -> Void)?
    private var reload: (@MainActor () -> Void)?
    var holdsReads = false
    private var pendingReads: [CheckedContinuation<Void, Never>] = []
    var waitingReads: Int { pendingReads.count }

    func finishOldestRead() {
        guard !pendingReads.isEmpty else { return }
        pendingReads.removeFirst().resume()
    }

    func finishReads() {
        holdsReads = false
        let reads = pendingReads
        pendingReads = []
        for read in reads { read.resume() }
    }

    func calendars() -> [CalendarInfo] { calendarList }
    func isRestricted() -> Bool { restricted }

    func events(in window: DateInterval, calendarIDs: Set<String>?) async -> [AgendaEvent] {
        windows.append(window)
        requestedCalendars.append(calendarIDs)
        let matching = eventList.filter { $0.end > window.start && $0.start < window.end && (calendarIDs?.contains($0.calendarID) ?? true) }
        if holdsReads { await withCheckedContinuation { pendingReads.append($0) } }
        return matching
    }

    func observeChanges(
        invalidate: @escaping @MainActor () -> Void,
        reload: @escaping @MainActor () -> Void
    ) -> () -> Void {
        observing += 1
        self.invalidate = invalidate
        self.reload = reload
        return { [weak self] in
            self?.observing -= 1
            self?.invalidate = nil
            self?.reload = nil
        }
    }

    func notifyStoreChange() { invalidate?() }
    func finishDebounce() { reload?() }

    func change() {
        notifyStoreChange()
        finishDebounce()
    }
}

@MainActor
final class Rig {
    let source = FakeSource()
    var now = t0
    var status: NotchPermissionStatus
    var requestResult: Bool
    private(set) var requests: [NotchPermission] = []
    private(set) var published: [Activity] = []
    private(set) var ended: [String] = []
    private(set) var opened: [URL] = []
    private(set) var settingsOpened = 0
    /// Whether the module has asked before, as its defaults would say.
    var hasAsked: Bool
    private(set) var recordedAsks = 0
    private(set) var saved: [CalendarSetting] = []
    private(set) var timers: [(date: Date, action: @MainActor () -> Void, cancelled: Bool)] = []
    let controller: CalendarController

    init(status: NotchPermissionStatus = .granted, requestResult: Bool = true, settings: CalendarSettings = CalendarSettings(), hasAsked: Bool = false) {
        self.status = status
        self.requestResult = requestResult
        self.hasAsked = hasAsked
        let holder = Holder()
        let services = CalendarServices(
            source: source,
            permissionStatus: { _ in holder.rig?.status ?? .notAsked },
            requestPermission: { permission in
                holder.rig?.requests.append(permission)
                if holder.rig?.requestResult == true { holder.rig?.status = .granted } else { holder.rig?.status = .denied }
                return holder.rig?.requestResult ?? false
            },
            publish: { holder.rig?.published.append($0) },
            end: { holder.rig?.ended.append($0) },
            activityID: { ActivityID(module: "calendar", key: $0) },
            clock: { holder.rig?.now ?? t0 },
            fireAt: { date, action in
                guard let rig = holder.rig else { return {} }
                rig.timers.append((date, action, false))
                let index = rig.timers.count - 1
                return { rig.timers[index].cancelled = true }
            },
            openLink: { holder.rig?.opened.append($0) },
            openSystemSettings: { holder.rig?.settingsOpened += 1 },
            hasAskedForAccess: { holder.rig?.hasAsked ?? false },
            recordAskedForAccess: {
                holder.rig?.hasAsked = true
                holder.rig?.recordedAsks += 1
            },
            log: { _, _ in /* Not checked here. */ }
        )
        controller = CalendarController(services: services, settings: settings) { _, setting in holder.rig?.saved.append(setting) }
        holder.rig = self
    }

    private final class Holder {
        weak var rig: Rig?
    }

    /// The timers that were set and not cancelled.
    var liveTimers: [(date: Date, action: @MainActor () -> Void, cancelled: Bool)] {
        timers.filter { !$0.cancelled }
    }

    func settle() async {
        await controller.read()
    }

    func startAndRead() async {
        controller.start()
        await until { controller.reads > 0 }
        await settle()
    }

    func activities(_ key: String) -> [Activity] {
        published.filter { $0.id.key == key }
    }
}

@MainActor
@Suite("Calendar asks for access once, when it is turned on, and reads only with it")
struct CalendarAccessFlowTests {
    @Test("Nothing is asked and nothing is read before the module starts")
    func creatingIsInert() {
        let rig = Rig(status: .notAsked)
        #expect(rig.requests.isEmpty)
        #expect(rig.source.windows.isEmpty)
        #expect(rig.source.observing == 0)
        #expect(rig.timers.isEmpty)
    }

    @Test("Turning it on with no answer yet asks for Calendar once, then reads once it is granted")
    func asksOnStart() async {
        let rig = Rig(status: .notAsked, requestResult: true)
        rig.source.eventList = [makeEvent("a", 10, 20)]
        rig.controller.start()
        await until { !(rig.controller.events.isEmpty) }
        #expect(rig.requests == [.calendars])
        #expect(rig.controller.access == .granted)
        #expect(rig.controller.events.map(\.id) == ["a"])
        rig.controller.start()
        #expect(rig.requests == [.calendars], "starting twice doesn't ask twice")
    }

    @Test("A start after the question was asked, with the status still undecided, asks nothing: the page waits and offers Ask")
    func noPromptAtLaunch() async {
        let rig = Rig(status: .notAsked, hasAsked: true)
        rig.controller.start()
        for _ in 0 ..< 20 { await Task.yield() }
        #expect(rig.requests.isEmpty, "nothing prompts at launch")
        #expect(rig.controller.access == .notAsked)
        #expect(rig.controller.emptyState(at: t0) == .waitingForAccess)
        #expect(CalendarEmptyState.waitingForAccess.offersAsk)
        #expect(rig.source.windows.isEmpty)
        // The button asks, once.
        rig.controller.askForAccess()
        await until { !(rig.controller.access == .notAsked) }
        #expect(rig.requests == [.calendars])
        #expect(rig.controller.access == .granted)
    }

    @Test("The first switch-on asks by itself and records that it did")
    func firstAskIsRecorded() async {
        let rig = Rig(status: .notAsked, requestResult: false)
        rig.controller.start()
        await until { !(rig.controller.access == .notAsked) }
        #expect(rig.requests == [.calendars])
        #expect(rig.recordedAsks == 1)
        #expect(rig.hasAsked)
    }

    @Test("The first start is recorded whatever the status: restricted first, then undetermined at a later start, asks nothing")
    func firstStartIsRecordedWhateverTheStatus() async {
        let rig = Rig(status: .denied)
        rig.source.restricted = true
        rig.controller.start()
        #expect(rig.recordedAsks == 1)
        #expect(rig.hasAsked)
        rig.controller.stop()
        // The profile is lifted and the status is undecided: the next start is a launch, not a switch-on.
        rig.source.restricted = false
        rig.status = .notAsked
        rig.controller.start()
        for _ in 0 ..< 20 { await Task.yield() }
        #expect(rig.requests.isEmpty, "no prompt")
        #expect(rig.controller.emptyState(at: t0) == .waitingForAccess)
        #expect(rig.recordedAsks == 1, "recorded once")
    }

    @Test("A profile that prevents access reads as managed, with no System Settings button")
    func restricted() {
        let rig = Rig(status: .denied)
        rig.source.restricted = true
        rig.controller.start()
        #expect(rig.controller.access == .restricted)
        #expect(rig.controller.emptyState(at: t0) == .managed)
        #expect(CalendarEmptyState.managed.offersSystemSettings == false)
        #expect(rig.requests.isEmpty)
    }

    @Test("A decline shows the no-access state and reads nothing, with a button to System Settings")
    func declined() async {
        let rig = Rig(status: .notAsked, requestResult: false)
        rig.source.eventList = [makeEvent("a", 10, 20)]
        rig.controller.start()
        await until { !(rig.controller.access == .notAsked) }
        #expect(rig.controller.access == .denied)
        #expect(rig.source.windows.isEmpty, "no event is read without full access")
        #expect(rig.source.observing == 0)
        #expect(rig.controller.emptyState(at: t0) == .noAccess)
        rig.controller.openSystemSettings()
        #expect(rig.settingsOpened == 1)
        #expect(rig.published.isEmpty)
    }

    @Test("Access already denied or write-only is shown and never asked again")
    func alreadyDenied() {
        let rig = Rig(status: .denied)
        rig.controller.start()
        #expect(rig.requests.isEmpty)
        #expect(rig.controller.access == .denied)
        #expect(rig.controller.emptyState(at: t0) == .noAccess)
        #expect(rig.source.windows.isEmpty)
    }

    @Test("Access granted in System Settings later is picked up when the page shows")
    func grantedLater() async {
        let rig = Rig(status: .denied)
        rig.source.eventList = [makeEvent("a", 10, 20)]
        rig.controller.start()
        rig.status = .granted
        rig.controller.refreshAccess()
        await until { !(rig.controller.events.isEmpty) }
        #expect(rig.controller.access == .granted)
        #expect(rig.controller.events.map(\.id) == ["a"])
        rig.status = .denied
        rig.controller.refreshAccess()
        #expect(rig.controller.events.isEmpty)
        #expect(rig.source.observing == 0)
        #expect(rig.liveTimers.isEmpty)
    }
}

@MainActor
@Suite("Calendar reads the events, with the calendars chosen, and follows changes without polling")
struct CalendarReadingTests {
    @Test("The window runs from 15 minutes back to a day ahead")
    func window() async {
        let rig = Rig()
        await rig.startAndRead()
        let window = rig.source.windows.last
        #expect(window?.start == t0.addingTimeInterval(-900))
        #expect(window?.end == t0.addingTimeInterval(24 * 3600))
    }

    @Test("Unchecking a calendar immediately clears its cached events, ear and warning")
    func uncheckingCalendarClearsItsEventsImmediately() async {
        let rig = Rig()
        rig.source.eventList = [
            makeEvent("meeting", -5, 25, calendar: "c"),
            makeEvent("warning", 2, 32, calendar: "c"),
            makeEvent("kept", 60, 80, calendar: "d"),
        ]
        await rig.startAndRead()
        #expect(rig.controller.warnedEvent?.id == "warning")
        #expect(!rig.activities(CalendarActivity.meeting).isEmpty)
        let priorEnds = rig.ended.count
        rig.controller.update(.chosenCalendars) { $0.chosenCalendars = ["d"] }
        rig.controller.update(.showsAllCalendars) { $0.showsAllCalendars = false }
        // No await. EventKit's replacement query cannot have run.
        #expect(rig.controller.events.map(\.id) == ["kept"])
        #expect(rig.controller.warnedEvent == nil)
        let ends = rig.ended.dropFirst(priorEnds)
        #expect(ends.contains(CalendarActivity.meeting))
        #expect(ends.contains(CalendarActivity.countdown))
    }

    @Test("An older read cannot return events from a newly excluded calendar")
    func olderReadRespectsCurrentSelection() async throws {
        let rig = Rig()
        rig.source.eventList = [makeEvent("excluded", 5, 10, calendar: "c"), makeEvent("kept", 6, 11, calendar: "d")]
        await rig.startAndRead()
        rig.source.holdsReads = true
        defer {
            rig.controller.stop()
            rig.source.finishReads()
        }
        let reading = Task { await rig.controller.read() }
        await until { rig.source.waitingReads == 1 }
        try #require(rig.source.waitingReads == 1)
        rig.controller.update(.chosenCalendars) { $0.chosenCalendars = ["d"] }
        rig.controller.update(.showsAllCalendars) { $0.showsAllCalendars = false }
        await until { rig.source.waitingReads == 2 }
        try #require(rig.source.waitingReads == 2)
        rig.source.finishOldestRead()
        await reading.value
        #expect(rig.controller.events.map(\.id) == ["kept"])
    }

    @Test("Every calendar is read by default, and only the chosen ones when not")
    func calendarsChosen() async {
        let rig = Rig()
        rig.source.eventList = [makeEvent("a", 5, 10, calendar: "c"), makeEvent("b", 6, 11, calendar: "d")]
        await rig.startAndRead()
        #expect(rig.controller.events.map(\.id) == ["a", "b"])
        #expect(rig.source.requestedCalendars.last == .some(nil))
        rig.controller.update(.showsAllCalendars) { $0.showsAllCalendars = false }
        rig.controller.update(.chosenCalendars) { $0.chosenCalendars = ["d"] }
        await rig.settle()
        #expect(rig.controller.events.map(\.id) == ["b"])
        #expect(rig.source.requestedCalendars.last == .some(["d"]))
        #expect(rig.saved == [.showsAllCalendars, .chosenCalendars])
        // None chosen: nothing is read and the page says so.
        rig.controller.update(.chosenCalendars) { $0.chosenCalendars = [] }
        await rig.settle()
        #expect(rig.controller.events.isEmpty)
        #expect(rig.controller.emptyState(at: t0) == .noCalendarsChosen)
    }

    @Test("A change in the store reads again, with no polling: one timer is set at a time")
    func storeChanged() async {
        let rig = Rig()
        rig.source.eventList = [makeEvent("a", 40, 50)]
        await rig.startAndRead()
        let reads = rig.controller.reads
        #expect(rig.source.observing == 1)
        rig.source.eventList.append(makeEvent("b", 60, 70))
        rig.source.change()
        await until { !(rig.controller.reads == reads) }
        await rig.settle()
        #expect(rig.controller.events.map(\.id) == ["a", "b"])
        #expect(rig.liveTimers.count == 1, "only the latest timer is live")
        #expect(rig.timers.dropLast().allSatisfy { $0.cancelled })
    }

    @Test("Stopping cancels the timer, stops listening and ends what was published")
    func stopping() async {
        let rig = Rig()
        rig.source.eventList = [makeEvent("a", -5, 20)]
        await rig.startAndRead()
        #expect(rig.liveTimers.count == 1)
        rig.controller.stop()
        #expect(rig.liveTimers.isEmpty)
        #expect(rig.source.observing == 0)
        #expect(rig.ended.contains(CalendarActivity.meeting) && rig.ended.contains(CalendarActivity.warning) && rig.ended.contains(CalendarActivity.countdown))
        #expect(rig.controller.events.isEmpty)
        #expect(rig.controller.timerDate == nil)
    }
}

@MainActor
@Suite("The ear, the warning banner and the one timer")
struct CalendarBoundaryTests {
    @Test("A meeting in progress is published for the ear until it ends, and ended when there is none")
    func ear() async {
        let rig = Rig()
        rig.source.eventList = [makeEvent("a", -10, 20)]
        await rig.startAndRead()
        let activity = rig.activities(CalendarActivity.meeting).last
        #expect(activity?.lanes == [.trailing, .center])
        #expect(activity?.interruption == .passive)
        #expect(activity?.expiresAt == t0.addingTimeInterval(20 * 60))
        rig.now = t0.addingTimeInterval(30 * 60)
        rig.controller.reconcile()
        #expect(rig.ended.contains(CalendarActivity.meeting))
    }

    @Test("Access revoked at a boundary clears the ear and the warning at once, and sets no timer")
    func revokedAtABoundary() async {
        let rig = Rig()
        rig.source.eventList = [makeEvent("a", -10, 20), makeEvent("b", 3, 30)]
        await rig.startAndRead()
        #expect(!rig.activities(CalendarActivity.meeting).isEmpty)
        #expect(rig.controller.warnedEvent?.id == "b")
        rig.status = .denied
        rig.now = t0.addingTimeInterval(60)
        rig.liveTimers.last?.action()
        #expect(rig.controller.access == .denied)
        #expect(rig.controller.events.isEmpty)
        #expect(rig.controller.warnedEvent == nil)
        #expect(rig.ended.contains(CalendarActivity.meeting))
        #expect(rig.ended.contains(CalendarActivity.warning))
        #expect(rig.ended.contains(CalendarActivity.countdown))
        #expect(rig.liveTimers.isEmpty)
        #expect(rig.source.observing == 0)
    }

    @Test("A store change, a reload and a wake each read the access again, and a late Allow starts reading")
    func accessReread() async {
        let rig = Rig(status: .denied)
        rig.source.eventList = [makeEvent("a", 10, 20)]
        rig.controller.start()
        #expect(rig.source.windows.isEmpty)
        rig.status = .granted
        rig.controller.didWake()
        await until { !(rig.controller.events.isEmpty) }
        #expect(rig.controller.events.map(\.id) == ["a"])
        rig.status = .denied
        rig.source.change()
        #expect(rig.controller.events.isEmpty)
        rig.status = .granted
        rig.controller.reload()
        await until { !(rig.controller.events.isEmpty) }
        #expect(rig.controller.events.map(\.id) == ["a"])
    }

    @Test("The ear and the countdown also use the centre lane, so a display without a notch's Capsule shows them")
    func lanes() async {
        let rig = Rig()
        rig.source.eventList = [makeEvent("a", -10, 20), makeEvent("b", 3, 30)]
        await rig.startAndRead()
        #expect(rig.activities(CalendarActivity.meeting).last?.lanes == [.trailing, .center])
        #expect(rig.activities(CalendarActivity.countdown).last?.lanes == [.trailing, .center])
    }

    @Test("Chosen calendars that no longer exist are said so, not shown as nothing coming up")
    func chosenGone() async {
        let rig = Rig()
        await rig.startAndRead()
        rig.controller.update(.showsAllCalendars) { $0.showsAllCalendars = false }
        rig.controller.update(.chosenCalendars) { $0.chosenCalendars = ["gone"] }
        await rig.settle()
        #expect(rig.controller.emptyState(at: t0) == .chosenCalendarsGone)
        rig.controller.update(.chosenCalendars) { $0.chosenCalendars = ["d"] }
        await rig.settle()
        #expect(rig.controller.emptyState(at: t0) == .nothingComing)
    }

    @Test("The warning's banner lasts the chosen length, then the countdown goes on")
    func warningBannerLength() async {
        var settings = CalendarSettings()
        settings.warningBannerSeconds = 30
        let rig = Rig(settings: settings)
        rig.source.eventList = [makeEvent("a", 5, 60)]
        await rig.startAndRead()
        let warning = rig.activities(CalendarActivity.warning)
        #expect(warning.first?.expiresAt == rig.now.addingTimeInterval(30))
    }

    @Test("With the setting off no meeting is published")
    func earOff() async {
        var settings = CalendarSettings()
        settings.showsCurrentMeeting = false
        let rig = Rig(settings: settings)
        rig.source.eventList = [makeEvent("a", -10, 20)]
        await rig.startAndRead()
        #expect(rig.activities(CalendarActivity.meeting).isEmpty)
    }

    @Test("The warning is a banner for about eight seconds, then a countdown in the ear until the event starts, and only once")
    func warningFires() async {
        let rig = Rig()
        rig.source.eventList = [makeEvent("a", 30, 60, join: "https://zoom.us/j/1")]
        await rig.startAndRead()
        #expect(rig.activities(CalendarActivity.warning).isEmpty, "30 minutes ahead is outside the lead of 5")
        #expect(rig.controller.timerDate == t0.addingTimeInterval(25 * 60), "the timer sleeps until the warning begins")
        rig.now = t0.addingTimeInterval(25 * 60)
        rig.liveTimers.last?.action()
        let warning = rig.activities(CalendarActivity.warning)
        #expect(warning.count == 1)
        #expect(warning.first?.lanes == [.overlay])
        #expect(warning.first?.interruption == .active)
        #expect(warning.first?.expiresAt == rig.now.addingTimeInterval(CalendarSettings.defaultWarningBannerSeconds))
        let countdown = rig.activities(CalendarActivity.countdown)
        #expect(countdown.count == 1)
        #expect(countdown.first?.lanes == [.trailing, .center])
        #expect(countdown.first?.expiresAt == t0.addingTimeInterval(30 * 60))
        #expect(rig.controller.warnedEvent?.id == "a")
        #expect(rig.controller.timerDate == rig.now.addingTimeInterval(CalendarSettings.defaultWarningBannerSeconds), "the banner's end is the next boundary")
        // The banner's time passes: it ends, and the countdown stays.
        rig.now = rig.now.addingTimeInterval(CalendarSettings.defaultWarningBannerSeconds)
        rig.liveTimers.last?.action()
        #expect(rig.ended.contains(CalendarActivity.warning))
        #expect(!rig.ended.contains(CalendarActivity.countdown), "the ear keeps counting")
        #expect(rig.controller.warnedEvent?.id == "a")
        // A reload, a store change or the next boundary doesn't warn again.
        rig.now = t0.addingTimeInterval(27 * 60)
        await rig.settle()
        rig.controller.reconcile()
        #expect(rig.activities(CalendarActivity.warning).count == 1)
        #expect(rig.activities(CalendarActivity.countdown).count == 1)
        // At the start the warning ends.
        rig.now = t0.addingTimeInterval(30 * 60)
        rig.controller.reconcile()
        #expect(rig.controller.warnedEvent == nil)
        #expect(rig.ended.contains(CalendarActivity.countdown))
    }

    @Test("A cancelled or moved event ends its warning, and a Join link added late appears on it")
    func warningFollowsTheEvent() async {
        let rig = Rig()
        rig.source.eventList = [makeEvent("a", 3, 30)]
        await rig.startAndRead()
        #expect(rig.controller.warnedEvent?.joinLink == nil)
        // The link is added to the same event.
        rig.source.eventList = [makeEvent("a", 3, 30, join: "https://meet.google.com/abc-defg-hij")]
        rig.source.change()
        await until { !(rig.controller.warnedEvent?.joinLink == nil) }
        #expect(rig.controller.warnedEvent?.joinLink?.service == .googleMeet)
        // Cancelled: the warning, its banner and its countdown end.
        rig.source.eventList = []
        rig.source.change()
        await until { !(rig.controller.warnedEvent != nil) }
        #expect(rig.controller.warnedEvent == nil)
        #expect(rig.ended.contains(CalendarActivity.warning) && rig.ended.contains(CalendarActivity.countdown))
    }

    @Test("An event moved to another time (its id carries its start, so it is another id) ends the old warning and is warned about at its new time")
    func warningMoved() async {
        let rig = Rig()
        rig.source.eventList = [makeEvent("a|3", 3, 30)]
        await rig.startAndRead()
        #expect(rig.controller.warnedEvent?.id == "a|3")
        rig.source.eventList = [makeEvent("a|45", 45, 70)]
        rig.source.change()
        await until { rig.controller.warnedEvent == nil }
        #expect(rig.controller.warnedEvent == nil)
        #expect(rig.ended.contains(CalendarActivity.warning) && rig.ended.contains(CalendarActivity.countdown))
        #expect(rig.controller.timerDate == t0.addingTimeInterval(40 * 60), "its warning is a boundary again")
        // At minute 40 the new warning is given.
        rig.now = t0.addingTimeInterval(40 * 60)
        rig.liveTimers.last?.action()
        #expect(rig.controller.warnedEvent?.id == "a|45")
        #expect(rig.activities(CalendarActivity.warning).count == 2, "the first banner, and the new one at minute 40")
        #expect(rig.activities(CalendarActivity.warning).last?.expiresAt == rig.now.addingTimeInterval(CalendarSettings.defaultWarningBannerSeconds))
    }

    @Test("Turning the module on inside the lead warns at once; a lead that was changed doesn't warn again for the same event")
    func warningLead() async {
        let rig = Rig()
        rig.source.eventList = [makeEvent("a", 3, 30)]
        await rig.startAndRead()
        #expect(rig.activities(CalendarActivity.warning).count == 1)
        rig.controller.update(.warningLeadMinutes) { $0.warningLeadMinutes = 15 }
        #expect(rig.activities(CalendarActivity.warning).count == 1)
        #expect(rig.saved == [.warningLeadMinutes])
    }

    @Test("With warnings off nothing is warned and the timer only follows meetings")
    func warningOff() async {
        var settings = CalendarSettings()
        settings.warnsBeforeEvents = false
        let rig = Rig(settings: settings)
        rig.source.eventList = [makeEvent("a", 3, 30)]
        await rig.startAndRead()
        #expect(rig.activities(CalendarActivity.warning).isEmpty)
        #expect(rig.controller.timerDate == t0.addingTimeInterval(3 * 60), "the start, not the warning")
        rig.controller.update(.warnsBeforeEvents) { $0.warnsBeforeEvents = true }
        #expect(rig.activities(CalendarActivity.warning).count == 1)
        rig.controller.update(.warnsBeforeEvents) { $0.warnsBeforeEvents = false }
        #expect(rig.controller.warnedEvent == nil)
        #expect(rig.ended.contains(CalendarActivity.warning))
    }

    @Test("An all-day event never warns and never moves the timer")
    func allDay() async {
        let rig = Rig()
        rig.source.eventList = [makeEvent("d", -60, 600, allDay: true)]
        await rig.startAndRead()
        #expect(rig.activities(CalendarActivity.warning).isEmpty)
        #expect(rig.activities(CalendarActivity.meeting).isEmpty)
        #expect(rig.controller.timerDate == t0.addingTimeInterval(CalendarController.refreshInterval), "nothing ahead: the window is read again later")
    }

    @Test("With nothing ahead the one timer is the window's refresh, and when it fires the window is read again")
    func refreshTimer() async {
        let rig = Rig()
        await rig.startAndRead()
        #expect(rig.liveTimers.count == 1)
        #expect(rig.controller.timerDate == t0.addingTimeInterval(6 * 3600))
        let reads = rig.controller.reads
        rig.now = t0.addingTimeInterval(6 * 3600)
        rig.liveTimers.last?.action()
        await until { !(rig.controller.reads == reads) }
        #expect(rig.controller.reads > reads)
    }

    @Test("The window is read again six hours after it was last read, not six hours after the last recalculation")
    func sixHoursFromTheLastRead() async {
        let rig = Rig()
        rig.source.eventList = [makeEvent("a", 60, 90)]
        await rig.startAndRead()
        let readAt = t0
        // Hours later a boundary recalculates without reading; the refresh time doesn't slide with it.
        rig.now = t0.addingTimeInterval(4 * 3600)
        rig.controller.reconcile()
        #expect(rig.controller.timerDate == readAt.addingTimeInterval(CalendarController.refreshInterval))
        #expect(rig.controller.lastReadAt == readAt)
        // Past due, it is read at once.
        rig.now = t0.addingTimeInterval(7 * 3600)
        rig.controller.reconcile()
        #expect(rig.controller.timerDate == rig.now)
    }

    @Test("A boundary timer reconciles without reading the store again")
    func boundaryTimer() async {
        let rig = Rig()
        rig.source.eventList = [makeEvent("a", 10, 20)]
        await rig.startAndRead()
        let reads = rig.controller.reads
        rig.now = t0.addingTimeInterval(10 * 60)
        rig.liveTimers.last?.action()
        #expect(rig.controller.reads == reads)
        #expect(rig.activities(CalendarActivity.meeting).last?.expiresAt == t0.addingTimeInterval(20 * 60))
        #expect(rig.controller.timerDate == t0.addingTimeInterval(20 * 60), "the meeting's end is the next boundary")
    }

    @Test("The scrub moves the moment looked at, and the moment says what is current then")
    func scrub() async {
        let rig = Rig()
        rig.source.eventList = [makeEvent("a", 0, 30), makeEvent("b", 50, 60)]
        await rig.startAndRead()
        rig.controller.scrubMinutes = 15
        let moment = Agenda.moment(of: rig.controller.events, at: AgendaScrub.date(offsetMinutes: rig.controller.scrubMinutes, now: t0))
        #expect(moment.current.map(\.id) == ["a"])
        #expect(moment.next?.id == "b")
        rig.controller.scrubMinutes = 45
        #expect(Agenda.moment(of: rig.controller.events, at: AgendaScrub.date(offsetMinutes: rig.controller.scrubMinutes, now: t0)).current.isEmpty)
        #expect(rig.controller.emptyState(at: t0) == nil)
    }
}

@MainActor
@Suite("Join opens only a link that passes the check")
struct CalendarJoinTests {
    @Test("A validated link is opened as it is, and nothing else ever is")
    func opens() async {
        let rig = Rig()
        let meeting = makeEvent("a", 5, 30, join: "https://meet.google.com/abc-defg-hij")
        rig.source.eventList = [meeting]
        await rig.startAndRead()
        #expect(rig.controller.join(meeting))
        #expect(rig.opened == [URL(string: "https://meet.google.com/abc-defg-hij")])
        #expect(rig.opened.allSatisfy { $0.scheme == "https" })
        #expect(!rig.controller.join(makeEvent("b", 5, 30)), "an event with no link opens nothing")
        #expect(rig.opened.count == 1)
    }

    @Test("Join rechecks the calendar selection and access on a previously rendered event")
    func joinRejectsStaleSelectionAndAccess() async {
        let rig = Rig()
        let meeting = makeEvent("a", 5, 30, calendar: "c", join: "https://meet.google.com/abc-defg-hij")
        rig.source.eventList = [meeting]
        await rig.startAndRead()
        rig.controller.update(.chosenCalendars) { $0.chosenCalendars = ["d"] }
        rig.controller.update(.showsAllCalendars) { $0.showsAllCalendars = false }
        #expect(!rig.controller.join(meeting))
        rig.controller.update(.showsAllCalendars) { $0.showsAllCalendars = true }
        await until { rig.controller.events == [meeting] }
        #expect(rig.controller.events == [meeting])
        rig.status = .denied
        #expect(!rig.controller.join(meeting))
        #expect(rig.controller.events.isEmpty)
        #expect(rig.opened.isEmpty)
    }

    @Test("Join rejects a removed occurrence or a changed link", arguments: [false, true])
    func joinRequiresCurrentOccurrence(withReplacement: Bool) async {
        let rig = Rig()
        let meeting = makeEvent("a", 5, 30, join: "https://meet.google.com/abc-defg-hij")
        rig.source.eventList = [meeting]
        await rig.startAndRead()
        let replacement = makeEvent("a", 5, 30, join: "https://meet.google.com/klm-nopq-rst")
        rig.source.eventList = withReplacement ? [replacement] : []
        await rig.controller.read()
        #expect(rig.controller.events == rig.source.eventList)

        #expect(!rig.controller.join(meeting))
        #expect(rig.opened.isEmpty)
        if withReplacement { #expect(rig.controller.join(replacement)) }
    }

    @Test("Join refuses a link that was cleared from a still-listed occurrence")
    func joinRejectsClearedLink() async {
        let rig = Rig()
        let meeting = makeEvent("a", 5, 30, join: "https://meet.google.com/abc-defg-hij")
        rig.source.eventList = [meeting]
        await rig.startAndRead()
        rig.source.eventList = [makeEvent("a", 5, 30)]
        await rig.controller.read()
        #expect(rig.controller.events == rig.source.eventList)

        #expect(!rig.controller.join(meeting))
        #expect(rig.opened.isEmpty)
    }

    @Test("Join declines ended and all-day events even while they are cached", arguments: [false, true])
    func joinRequiresTimedAndUnendedOccurrence(allDay: Bool) async {
        let rig = Rig()
        let meeting = makeEvent("a", 5, 30, allDay: allDay, join: "https://meet.google.com/abc-defg-hij")
        rig.source.eventList = [meeting]
        await rig.startAndRead()
        if !allDay { rig.now = meeting.end }
        #expect(rig.controller.events == [meeting])

        #expect(!rig.controller.join(meeting))
        #expect(rig.opened.isEmpty)
    }

    @Test("Rechecking a calendar does not revive its old Join action before a read")
    func joinWaitsForRecheckedCalendar() async throws {
        let rig = Rig()
        let meeting = makeEvent("a", 5, 30, join: "https://meet.google.com/abc-defg-hij")
        rig.source.eventList = [meeting]
        await rig.startAndRead()
        rig.source.holdsReads = true
        defer { rig.source.finishReads() }
        rig.controller.update(.showsAllCalendars) { $0.showsAllCalendars = false }
        rig.controller.update(.chosenCalendars) { $0.chosenCalendars = [meeting.calendarID] }
        await until { rig.source.waitingReads == 1 }
        try #require(rig.source.waitingReads == 1)
        #expect(rig.controller.events.isEmpty)

        #expect(!rig.controller.join(meeting))
        #expect(rig.opened.isEmpty)
        rig.source.finishReads()
        await until { rig.controller.events == [meeting] }
        #expect(rig.controller.join(meeting))
    }

    @Test("A store change blocks Join until the event has been refreshed")
    func joinWaitsForStoreRefresh() async throws {
        let rig = Rig()
        let meeting = makeEvent("a", 5, 30, join: "https://meet.google.com/abc-defg-hij")
        rig.source.eventList = [meeting]
        await rig.startAndRead()
        rig.source.holdsReads = true
        defer { rig.source.finishReads() }
        rig.source.eventList.append(makeEvent("b", 60, 90))
        rig.source.change()
        await until { rig.source.waitingReads == 1 }
        try #require(rig.source.waitingReads == 1)
        #expect(rig.controller.events == [meeting])

        #expect(!rig.controller.join(meeting))
        #expect(rig.opened.isEmpty)
        rig.source.finishReads()
        // An unrelated store edit can leave this occurrence, and its link, unchanged.
        await until { rig.controller.events == rig.source.eventList }
        #expect(rig.controller.events == rig.source.eventList)
        #expect(rig.controller.join(meeting))
    }

    @Test("A store notification blocks Join before the debounced reload")
    func storeNotificationImmediatelyInvalidatesJoin() async throws {
        let rig = Rig()
        let meeting = makeEvent("a", 5, 30, join: "https://meet.google.com/abc-defg-hij")
        let updated = makeEvent("a", 5, 30, join: "https://meet.google.com/klm-nopq-rst")
        let updatedURL = try #require(updated.joinLink?.url)
        rig.source.eventList = [meeting]
        await rig.startAndRead()
        try #require(rig.controller.events == [meeting])

        rig.source.eventList.append(makeEvent("other", 60, 90))
        rig.source.holdsReads = true
        defer { rig.source.finishReads() }
        let superseded = Task { await rig.controller.read() }
        await until { rig.source.waitingReads == 1 }
        try #require(rig.source.waitingReads == 1)
        let readsBeforeNotification = rig.controller.reads

        rig.source.eventList = [updated]
        rig.source.notifyStoreChange()
        #expect(rig.controller.reads == readsBeforeNotification)
        #expect(!rig.controller.join(meeting))
        #expect(rig.opened.isEmpty)

        rig.source.finishReads()
        await superseded.value
        #expect(rig.controller.events == [meeting], "The in-flight read has been superseded")
        #expect(!rig.controller.join(meeting), "The old read cannot make the cached occurrence current")

        rig.source.finishDebounce()
        await until { rig.controller.events == [updated] }
        try #require(rig.controller.events == [updated])
        #expect(!rig.controller.join(meeting))
        #expect(rig.controller.join(updated))
        #expect(rig.opened == [updatedURL])
    }

    @Test("Events with a refused link have none: look-alikes and other schemes never become one")
    func refusedLinksNeverOpen() {
        for text in ["https://zoom.us.evil.example.com/j/1", "http://zoom.us/j/1", "zoommtg://zoom.us/join", "https://zoom.us:8443/j/1"] {
            let event = makeEvent("x", 5, 30, join: text)
            #expect(event.joinLink == nil, "\(text)")
        }
    }
}


@MainActor
@Suite("A burst of store changes is one read, and a cancelled one is none")
struct DebouncedHandlerTests {
    @Test("Five changes in a burst call the handler once, after the quiet")
    func burst() async {
        var calls = 0
        let debounce = DebouncedHandler(delay: .milliseconds(30)) { calls += 1 }
        for _ in 0 ..< 5 { debounce.fire() }
        #expect(calls == 0, "not before the quiet")
        await until { calls > 0 }
        try? await Task.sleep(for: .milliseconds(80))
        #expect(calls == 1)
        // A later change is a new burst.
        debounce.fire()
        await until { calls == 2 }
        #expect(calls == 2)
    }

    @Test("Cancelling gives no call, and a change after it starts afresh")
    func cancelled() async {
        var calls = 0
        let debounce = DebouncedHandler(delay: .milliseconds(30)) { calls += 1 }
        debounce.fire()
        debounce.cancel()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(calls == 0)
        debounce.fire()
        await until { calls == 1 }
        #expect(calls == 1)
    }
}
