//
//  WidgetEngine.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

/// Where a widget's item is drawn: the menu bar in the app, a stand-in in tests.
@MainActor
protocol WidgetItemPublishing: AnyObject {
    func apply(_ presentation: WidgetPresentation, for widget: WidgetDefinition)
    /// Takes the widget's item away. A permanent removal (the widget was deleted) also forgets what
    /// the system saved for the item; a switch-off keeps it so the item comes back published.
    func remove(widget: WidgetDefinition, permanently: Bool)
}

/// Runs the widgets the user made: keeps the library, evaluates each enabled widget through
/// WidgetEvaluator at the pace its steps need, and hands what changed to the publisher.
@MainActor
@Observable
final class WidgetEngine {
    static let shared = WidgetEngine()

    /// Every widget, enabled or not, in the order made.
    private(set) var widgets: [WidgetDefinition] = [] {
        didSet { fastestInterval = nil }
    }
    /// Why the saved widgets can't be changed, if they can't.
    private(set) var readOnlyReason: WidgetLibrary.ReadOnlyReason?

    @ObservationIgnored private let store: any WidgetLibraryStoring
    @ObservationIgnored private let publisher: any WidgetItemPublishing
    @ObservationIgnored private let readings: any ReadingsProviding
    @ObservationIgnored private let external: any ExternalValuesProviding
    @ObservationIgnored private let actions: any ActionEnvironment
    @ObservationIgnored private let offersNowPlaying: Bool
    @ObservationIgnored private var unreadable: [JSONValue] = []
    @ObservationIgnored private var states: [UUID: FlowState] = [:]
    @ObservationIgnored private var started: [UUID: Date] = [:]
    @ObservationIgnored private var shown: [UUID: Shown] = [:]
    /// The one-shot timer for the next wake: the sampled sources' next beat or an external source's next due time,
    /// whichever comes first. It is armed again after every wake.
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var timerFireDate: Date?
    /// What the system was last read as, and when. A finished read of a script or page evaluates again with
    /// these, so it never reads the system's counters over a window of a few milliseconds.
    @ObservationIgnored private var lastReading: SourceReadings?
    /// When the sampled sources are next due to be read. It moves on by whole beats from the date it had, so a
    /// wake that comes late doesn't push every later beat back (ExternalSources.nextDue's rule).
    @ObservationIgnored private var nextBeat: Date?
    /// How many times the timer has fired, for tests.
    @ObservationIgnored private(set) var wakeCount = 0
    /// The fastest interval of the enabled widgets, kept until the widgets change: every finished read asks for it.
    @ObservationIgnored private var fastestInterval: TimeInterval??
    @ObservationIgnored private var isStarted = false
    /// Whether Rebrab has hidden the module's items. Nothing is read or refreshed while it has.
    @ObservationIgnored private var isHidden = false

    /// What the publisher was last given for a widget.
    private struct Shown: Equatable {
        let presentation: WidgetPresentation
        let widget: WidgetDefinition
    }

    init(
        store: any WidgetLibraryStoring = DefaultsWidgetStore(),
        publisher: any WidgetItemPublishing = WidgetItemPublisher.shared,
        readings: any ReadingsProviding = SystemReadings(),
        external: any ExternalValuesProviding = ExternalSources(),
        actions: any ActionEnvironment = SystemActionEnvironment.shared,
        offersNowPlaying: Bool = NowPlayingReport.isOffered
    ) {
        self.store = store
        self.publisher = publisher
        self.readings = readings
        self.external = external
        self.actions = actions
        self.offersNowPlaying = offersNowPlaying
        self.external.onNewValue = { [weak self] in
            self?.republish()
            // That may have started the read the timer is armed for.
            self?.arm(now: Date())
        }
        self.external.onScheduleChange = { [weak self] in self?.arm(now: Date()) }
    }

    isolated deinit {
        timer?.invalidate()
        readings.stop()
        external.stopAll()
    }

    /// Loads the widgets and puts the enabled ones in the menu bar. Running is what "on" means for
    /// the module.
    func start(now: Date = Date()) {
        guard !isStarted else { return }
        isStarted = true
        let library = store.load()
        widgets = library.widgets
        unreadable = library.unreadable
        readOnlyReason = library.readOnlyReason
        refresh(now: now)
    }

    /// Stops the timer and every read, and takes the items down with the module.
    func stop() {
        disarm()
        readings.stop()
        external.stopAll()
        isStarted = false
    }

    /// Follows Rebrab hiding or showing the module's items. While hidden, nothing runs: no timer, no
    /// file reads and no captures.
    func setHidden(_ hidden: Bool, now: Date = Date()) {
        guard hidden != isHidden else { return }
        isHidden = hidden
        refresh(now: now)
    }

    var activeWidgets: [WidgetDefinition] {
        widgets.filter(\.isEnabled)
    }

    var inactiveWidgets: [WidgetDefinition] {
        widgets.filter { !$0.isEnabled }
    }

    /// How many saved widgets this version couldn't read, left as they were.
    var unreadableCount: Int {
        unreadable.count
    }

    // MARK: Editing

    /// Adds the widget or replaces the one with its id. Returns what stops it being saved, if anything.
    @discardableResult
    func save(_ widget: WidgetDefinition, now: Date = Date()) -> [WidgetIssue] {
        guard readOnlyReason == nil else { return [.libraryIsReadOnly] }
        var widget = widget
        widget.title = widget.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let issues = WidgetValidator.issues(in: widget, among: widgets)
        guard issues.isEmpty else { return issues }
        let previous = widgets.first { $0.id == widget.id }
        if let index = widgets.firstIndex(where: { $0.id == widget.id }) {
            widgets[index] = widget
        } else {
            widgets.append(widget)
        }
        persist()
        if widget.isEnabled {
            started[widget.id] = started[widget.id] ?? now
        }
        refresh(now: now)
        // An edit that takes away the last entry able to show the icons leaves them as a delete would.
        if let previous { restoreDesktopIconsIfLeftHidden(after: previous) }
        return []
    }

    func setEnabled(_ isEnabled: Bool, widgetID: UUID, now: Date = Date()) {
        guard readOnlyReason == nil,
              let index = widgets.firstIndex(where: { $0.id == widgetID }), widgets[index].isEnabled != isEnabled
        else { return }
        widgets[index].isEnabled = isEnabled
        persist()
        refresh(now: now)
    }

    func delete(widgetID: UUID, now: Date = Date()) {
        guard readOnlyReason == nil, let widget = widgets.first(where: { $0.id == widgetID }) else { return }
        widgets.removeAll { $0.id == widgetID }
        persist()
        forget(widgetID)
        publisher.remove(widget: widget, permanently: true)
        refresh(now: now)
        restoreDesktopIconsIfLeftHidden(after: widget)
    }

    /// Deleting a widget, or editing its last desktop icons entry away, puts the icons back if it hid them.
    private func restoreDesktopIconsIfLeftHidden(after deleted: WidgetDefinition) {
        guard deleted.changesDesktopIcons, !widgets.contains(where: \.changesDesktopIcons), actions.desktopIconsBackup != nil else { return }
        let environment = actions
        Task { @MainActor in
            _ = await ActionRunner.run(WidgetAction(kind: WidgetAction.desktopIcons, target: "show"), in: environment)
        }
    }

    private func persist() {
        store.save(WidgetLibrary(widgets: widgets, unreadable: unreadable, readOnlyReason: readOnlyReason))
    }

    private func forget(_ id: UUID) {
        shown[id] = nil
        states[id] = nil
        started[id] = nil
        external.forget(widgetID: id)
    }

    private func refresh(now: Date) {
        guard isStarted else { return }
        tick(now: now)
        arm(now: now)
    }

    // MARK: Running

    /// One evaluation of every enabled widget. Only a presentation that changed reaches the publisher.
    func tick(now: Date) {
        // A read that finishes after the engine stopped is nothing to act on.
        guard isStarted else { return }
        let active = activeWidgets
        let activeIDs = Set(active.map(\.id))
        for (id, item) in shown where !activeIDs.contains(id) {
            publisher.remove(widget: item.widget, permanently: false)
            forget(id)
        }
        // Before the early return below: the last widget going away, or switched off, lets go of the file, and the items
        // being hidden doesn't, since a hide isn't a step going away.
        if offersNowPlaying {
            external.setNowPlayingFields(active.reduce(into: Set()) { $0.formUnion($1.nowPlayingFields) })
        }
        guard !active.isEmpty, !isHidden else {
            readings.stop()
            external.stopAll()
            lastReading = nil
            nextBeat = nil
            return
        }
        let needs = active.reduce(into: SourceNeeds()) { $0.formUnion($1.sourceNeeds) }
        let reading = readings.read(needs: needs, now: now)
        lastReading = reading
        // On a beat that is due the next one is a whole beat on from it; a tick made at another time (a save) starts
        // the beat over from now.
        nextBeat = requiredInterval.map { beat in
            let onBeat = nextBeat.map { now >= $0.addingTimeInterval(-ExternalSources.clockAllowance) } ?? false
            return ExternalSources.nextDue(after: onBeat ? nextBeat : nil, now: now, every: beat)
        }
        evaluate(active, reading: reading, now: now)
    }

    /// Evaluates again with the last readings, for a script or page whose read just finished or came due. The
    /// system isn't read: the beat of the sampled sources is theirs alone.
    private func republish() {
        guard isStarted, !isHidden, let reading = lastReading else { return }
        evaluate(activeWidgets, reading: reading, now: Date())
    }

    private func evaluate(_ active: [WidgetDefinition], reading: SourceReadings, now: Date) {
        for widget in active {
            let startedAt = started[widget.id] ?? now
            started[widget.id] = startedAt
            let context = FlowContext(
                now: now, startedAt: startedAt, readings: reading, external: external.values(for: widget, now: now)
            )
            let result = WidgetEvaluator.evaluate(widget, context: context, state: states[widget.id] ?? [:])
            states[widget.id] = result.state
            let latest = Shown(presentation: result.presentation, widget: widget)
            if shown[widget.id] != latest {
                shown[widget.id] = latest
                publisher.apply(result.presentation, for: widget)
            }
        }
    }

    /// How often the sampled sources need reading: the fastest any active widget needs. A widget that never
    /// changes needs no timer, a script or page is woken for by its own due time, and nothing runs while the
    /// items are hidden.
    var requiredInterval: TimeInterval? {
        guard !isHidden else { return nil }
        if let fastestInterval { return fastestInterval }
        let fastest = activeWidgets.compactMap(\.refreshInterval).min()
        fastestInterval = .some(fastest)
        return fastest
    }

    /// The least the timer is ever set ahead.
    static let leastWake: TimeInterval = 0.05

    /// The date of the next beat, for tests.
    var nextBeatForTesting: Date? { nextBeat }

    /// Arms the one timer for the earlier of the next beat and the next due time of a script or page.
    private func arm(now: Date) {
        guard isStarted, !isHidden else {
            disarm()
            return
        }
        let beat = requiredInterval
        // A beat that was just shortened is not left waiting for the old one.
        if let beat { nextBeat = min(nextBeat ?? now.addingTimeInterval(beat), now.addingTimeInterval(beat)) } else { nextBeat = nil }
        let beatDate = nextBeat
        guard var next = [beatDate, external.earliestDue].compactMap({ $0 }).min() else {
            disarm()
            return
        }
        // Never a timer for a moment that has all but passed: a due time already behind (a read that outlasted
        // its interval) would otherwise fire again and again.
        next = max(next, now.addingTimeInterval(Self.leastWake))
        if let armed = timerFireDate, timer?.isValid == true, abs(armed.timeIntervalSince(next)) < 0.001 { return }
        timer?.invalidate()
        timerFireDate = next
        let fire = Timer(timeInterval: max(next.timeIntervalSince(now), 0), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.wake() }
        }
        // Waking a little late costs less than waking on the dot, but a script's due time is kept close.
        fire.tolerance = next == beatDate ? min((beat ?? 0) * 0.2, 0.5) : 0.1
        RunLoop.main.add(fire, forMode: .common)
        timer = fire
    }

    private func disarm() {
        timer?.invalidate()
        timer = nil
        timerFireDate = nil
    }

    /// The timer fired: read the system if the beat is due, otherwise only start the script or page that is.
    private func wake() {
        timer = nil
        timerFireDate = nil
        wakeCount += 1
        let now = Date()
        if requiredInterval != nil, let due = nextBeat, now >= due.addingTimeInterval(-ExternalSources.clockAllowance) {
            tick(now: now)
        } else {
            // Only a script or page is due: start it, and leave the sampled sources to their own beat.
            republish()
        }
        arm(now: Date())
    }

    /// Whether the timer is running, for tests.
    var isTimerRunning: Bool {
        timer?.isValid == true
    }
}
