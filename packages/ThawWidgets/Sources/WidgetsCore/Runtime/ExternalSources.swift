//
//  ExternalSources.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit

/// Where the engine gets the values that need more than a quick read: random numbers, file contents,
/// a script's output, a web page, and the picture of another item (read from Rebrab's own image cache).
@MainActor
protocol ExternalValuesProviding: AnyObject {
    /// The latest value of each source node of the widget, by node id. Starts any read that is due.
    func values(for widget: WidgetDefinition, now: Date) -> [String: FlowValue]
    /// Drops what was kept for a widget that was deleted or switched off, and stops its reads.
    func forget(widgetID: UUID)
    /// Tells Rebrab which Now playing fields the enabled widgets need, as a union: a change asks it to write them (or to stop
    /// when there are none). It is told before the engine's early return, so the last widget going away or being switched
    /// off lets go, and it is told nothing by `stopAll`, since hiding is not a step going away.
    func setNowPlayingFields(_ fields: Set<NowPlayingReport.Field>)
    /// Stops every read, as when the items are hidden.
    func stopAll()
    /// Called when a read finishes with a value that differs from the last, so the widget shows it at once
    /// instead of at the next tick.
    var onNewValue: (@MainActor () -> Void)? { get set }
    /// Called whenever a read finishes, so the engine arms its timer for the new due date, changed value or not.
    var onScheduleChange: (@MainActor () -> Void)? { get set }
    /// The earliest time a script or page is due to be read again, or nil when none is waiting. The engine wakes
    /// for it, so a read isn't held back to the next beat of the sampled sources.
    var earliestDue: Date? { get }
}

@MainActor
final class ExternalSources: ExternalValuesProviding {
    /// Whether the web request switch for widgets is on, read again at every request.
    private let networkSwitch: @Sendable () -> Bool
    var onNewValue: (@MainActor () -> Void)?
    var onScheduleChange: (@MainActor () -> Void)?

    /// The earliest due time of a script or page that isn't being read now. A read in flight is left out: its due
    /// time is only a placeholder, and when it outlasts its interval it would be in the past, so the engine's timer
    /// would fire at once and again. Its end stores the real due time and calls `onScheduleChange`.
    var earliestDue: Date? {
        schedules.filter { $0.value.isExact && reads[$0.key] == nil }.map(\.value.due).min()
    }

    /// The pictures Rebrab has of menu bar items, by identifier.
    private let itemImages: @Sendable () -> [String: Data]
    /// What Rebrab says is playing, for the Now playing step.
    private let nowPlaying: NowPlayingFeed

    init(
        networkSwitch: (@Sendable () -> Bool)? = nil,
        itemImages: @escaping @Sendable () -> [String: Data] = { HostItemImageCache.read() },
        hostSuite: String? = ModuleLaunchEnvironment.hostBundleIdentifier(),
        nowPlaying: NowPlayingFeed = .shared
    ) {
        self.nowPlaying = nowPlaying
        self.networkSwitch = networkSwitch ?? { ExternalSources.hostNetworkSwitch(suite: hostSuite) }
        self.itemImages = itemImages
        self.hostSuite = hostSuite
        usesHostSwitch = networkSwitch == nil
        nowPlaying.observeChanges(owner: self) { [weak self] in self?.onNewValue?() }
    }

    private let hostSuite: String?

    /// With the host's own switch, a change shows at once, whatever the interval of the widgets that wait on it.
    /// The watcher is made when a page source first needs it and stopped with everything else.
    private let usesHostSwitch: Bool
    private var switchWatcher: NetworkSwitchWatcher?

    /// The switch, as Rebrab's settings keep it: in the host's defaults, which the module only reads.
    nonisolated static func hostNetworkSwitch(suite: String? = ModuleLaunchEnvironment.hostBundleIdentifier()) -> Bool {
        suite.flatMap(UserDefaults.init(suiteName:))?.bool(forKey: WidgetNetwork.accessKey) ?? false
    }

    private struct Key: Hashable {
        let widget: UUID
        let node: String
    }

    /// A read in flight. Its result is kept only while it is still the read the source is waiting for.
    private struct Read {
        let token: UUID
        let task: Task<Void, Never>
    }

    private var latest: [Key: FlowValue] = [:]
    /// When a source's next read is due, and the interval that set it.
    private struct Schedule {
        var due: Date
        var interval: Double
        /// A script or a page: due exactly when due, never early, and counted from when the last read ended.
        var isExact = false
    }

    /// Each source's schedule. It keeps to its own beat: a late tick doesn't move the next one.
    private var schedules: [Key: Schedule] = [:]
    /// The pace of each Web page step, and of no other: a script can have side effects, and Weather asks only when its
    /// widget starts and every 30 minutes, as docs/NETWORK.md says.
    private var pages: [Key: PagePace] = [:]
    private var reads: [Key: Read] = [:]
    /// What each file source was last reading, so a path edited in the editor drops the old value.
    private var targets: [Key: String] = [:]
    /// How many reads have been started, and how many values and pages are held, for tests.
    private(set) var startedReads = 0
    var heldValueCount: Int { latest.count }
    var heldPageCount: Int { pages.count }

    func values(for widget: WidgetDefinition, now: Date) -> [String: FlowValue] {
        var result: [String: FlowValue] = [:]
        var live: Set<Key> = []
        // Only the steps an output can reach are refreshed.
        for node in widget.reachableNodes {
            let key = Key(widget: widget.id, node: node.id)
            if refresh(node, key: key, now: now) { live.insert(key) }
            if let value = latest[key] { result[node.id] = value }
        }
        for key in allKeys where key.widget == widget.id && !live.contains(key) {
            drop(key)
        }
        return result
    }

    /// Starts the read of an external source that is due. Returns whether the node is one.
    private func refresh(_ node: WidgetNode, key: Key, now: Date) -> Bool {
        // A new step can have the id of a page step that was deleted.
        if case .urlRequest = node.kind {} else { pages[key] = nil }
        switch node.kind {
        case let .random(settings):
            let interval = max(settings.intervalSeconds, 0.5)
            if due(key, every: interval, now: now) {
                advance(key, every: interval, now: now)
                latest[key] = .number(ReadingMath.randomValue(settings, draw: Double.random(in: 0 ..< 1)))
            }
        case let .fileContents(settings):
            readFile(settings.path, key: key, now: now)
        case let .script(settings):
            runScript(settings, key: key, now: now)
        case let .urlRequest(settings):
            fetch(settings.url, interval: settings.intervalSeconds, format: .firstLine, key: key, now: now)
        case let .weather(settings):
            fetch(settings.address, interval: WeatherSettings.interval, format: .weather, key: key, now: now)
        case let .itemImage(settings):
            readItemImage(settings, key: key, now: now)
        case let .nowPlaying(settings):
            // The value is the file's, as the feed last read it; a change calls onNewValue, so no cadence is needed.
            latest[key] = nowPlaying.value(for: settings.field.reportField)
        default:
            return false
        }
        return true
    }

    private func readFile(_ path: String, key: Key, now: Date) {
        if let known = targets[key], known != path { drop(key) }
        targets[key] = path
        if due(key, every: 1, now: now) {
            run(key, every: 1, now: now) { FileContentsReader.firstLine(path: path) }
        }
    }

    /// The picture of another item comes from Rebrab's own image cache, read-only. Nothing is captured here,
    /// and without a picture in the cache the step has no value.
    private func readItemImage(_ settings: ItemImageSettings, key: Key, now: Date) {
        guard !settings.itemIdentifier.isEmpty else {
            drop(key)
            return
        }
        if let known = targets[key], known != settings.itemIdentifier { drop(key) }
        targets[key] = settings.itemIdentifier
        guard due(key, every: 2, now: now) else { return }
        let identifier = settings.itemIdentifier
        let images = itemImages
        run(key, every: 2, now: now) { images()[identifier].map { FlowValue.image($0) } }
    }

    /// A script source runs its program at most once per interval, and never while the last run goes on. The
    /// check of the program's file happens with the run, off the main thread, so a slow disk never holds a tick.
    private func runScript(_ settings: ScriptSettings, key: Key, now: Date) {
        let target = settings.selection?.id.uuidString
        if targets[key] != target { drop(key) }
        guard let target else {
            latest[key] = FlowValue.none
            return
        }
        targets[key] = target
        let interval = max(settings.intervalSeconds, ScriptSettings.minimumInterval)
        guard due(key, every: interval, now: now, exact: true) else { return }
        run(key, every: interval, now: now, keepsBeat: false) { await settings.read() }
    }

    /// A page or weather reading is requested at most once per interval, only with the switch on. A page that got no answer
    /// is asked for again in between (`PagePace`).
    private func fetch(_ address: String?, interval seconds: Double, format: WidgetNetwork.Format, key: Key, now: Date) {
        if usesHostSwitch, switchWatcher == nil {
            switchWatcher = NetworkSwitchWatcher(suite: hostSuite) { [weak self] in
                // The value may now show or go, and a due time may now be waiting or not.
                self?.onNewValue?()
                self?.onScheduleChange?()
            }
        }
        let switchOn = networkSwitch
        guard let address, switchOn() else {
            // With the switch off there is nothing to ask, and nothing from an earlier ask to keep.
            drop(key)
            pages[key]?.value = nil
            return
        }
        let target = format.rawValue + ":" + address
        if targets[key] != target { drop(key) }
        targets[key] = target
        let interval = max(seconds, URLRequestSettings.minimumInterval)
        guard due(key, every: interval, now: now, exact: true) else { return }
        // A step that was dropped is due at once, and a retry can be overdue: the page says whether it may ask yet.
        if let page = pages[key], page.holds(at: now) {
            if schedules[key] == nil, page.target == target { latest[key] = page.value }
            schedules[key] = Schedule(due: page.due(at: now), interval: interval, isExact: true)
            return
        }
        if format == .firstLine {
            pages = pages.filter { schedules[$0.key] != nil || now < $0.value.due(at: now) }
            pages[key, default: PagePace()].ask(target, now: now)
        }
        run(key, every: interval, now: now, keepsBeat: false) {
            try await WidgetNetwork.fetch(address, switchOn: switchOn, format: format)
        }
    }

    func forget(widgetID: UUID) {
        for key in allKeys where key.widget == widgetID {
            drop(key)
        }
    }

    func setNowPlayingFields(_ fields: Set<NowPlayingReport.Field>) {
        nowPlaying.setFields(fields)
    }

    func stopAll() {
        nowPlaying.stop()
        for key in allKeys {
            drop(key)
        }
        switchWatcher?.invalidate()
        switchWatcher = nil
    }

    private var allKeys: Set<Key> {
        Set(latest.keys).union(reads.keys).union(schedules.keys).union(targets.keys)
    }

    /// Forgets a source's value, cancels its read and makes any late result from it count for nothing.
    private func drop(_ key: Key) {
        reads[key]?.task.cancel()
        reads[key] = nil
        pages[key]?.drop(showing: latest[key])
        latest[key] = nil
        schedules[key] = nil
        targets[key] = nil
    }

    private func due(_ key: Key, every interval: Double, now: Date, exact: Bool = false) -> Bool {
        guard reads[key] == nil else { return false }
        let due = scheduledDue(key, every: interval)
        // A script or a page is promised never to run more often than its interval, so it gets no allowance for the clock.
        return exact ? (due.map { now >= $0 } ?? true) : Self.isDue(due, now: now)
    }

    private func advance(_ key: Key, every interval: Double, now: Date) {
        let next = Self.nextDue(after: scheduledDue(key, every: interval), now: now, every: interval)
        schedules[key] = Schedule(due: next, interval: interval)
    }

    /// When the source's next read is due. An interval edited since the last read moves it by the
    /// change, so shortening an hour to a second doesn't wait out the hour.
    private func scheduledDue(_ key: Key, every interval: Double) -> Date? {
        guard var schedule = schedules[key] else { return nil }
        if schedule.interval != interval {
            // Kept as moved, so the engine's wake date follows the edit: a longer interval isn't left in the past
            // and a shorter one isn't left far away.
            schedule.due = pages[key]?.move(by: interval - schedule.interval) ?? Self.rebased(schedule.due, from: schedule.interval, to: interval)
            schedule.interval = interval
            schedules[key] = schedule
            onScheduleChange?()
        }
        return schedule.due
    }

    nonisolated static func rebased(_ due: Date, from old: Double, to new: Double) -> Date {
        old == new ? due : due.addingTimeInterval(new - old)
    }

    /// Whether a read due at `due` is due now. A source never read is. The engine's timer fires late
    /// rather than early (its tolerance lets it wake less often), so the only allowance is for the
    /// timer's clock and the wall clock not agreeing to the millisecond.
    nonisolated static func isDue(_ due: Date?, now: Date) -> Bool {
        guard let due else { return true }
        return now >= due.addingTimeInterval(-clockAllowance)
    }

    /// When the read after one due at `previous` is due: one interval on, so a late beat doesn't push
    /// every later read back. When that would come less than half an interval from now (after sleep,
    /// hidden items or a slow read), it starts again from now, so two reads never come close together.
    nonisolated static func nextDue(after previous: Date?, now: Date, every seconds: Double) -> Date {
        let next = (previous ?? now).addingTimeInterval(seconds)
        let leastGap = max(seconds * 0.5, clockAllowance * 2)
        return next >= now.addingTimeInterval(leastGap) ? next : now.addingTimeInterval(seconds)
    }

    nonisolated static let clockAllowance = 0.05

    /// Starts a read. A sampled source keeps its beat; a script or a page doesn't (`keepsBeat: false`): its next
    /// read is a whole interval after this one ends, because it is promised never to run more often than that. Work that
    /// throws got no answer, which matters only to a page.
    private func run(
        _ key: Key,
        every seconds: Double,
        now: Date,
        keepsBeat: Bool = true,
        _ work: @escaping @Sendable () async throws -> FlowValue?
    ) {
        let token = UUID()
        startedReads += 1
        if keepsBeat {
            advance(key, every: seconds, now: now)
        } else {
            schedules[key] = Schedule(due: now.addingTimeInterval(seconds), interval: seconds, isExact: true)
        }
        let started = ContinuousClock.now
        let task = Task { [weak self] in
            // Off the main actor, and cancelled with the read that started it.
            let inner = Task.detached { try await work() }
            let result = await withTaskCancellationHandler { await inner.result } onCancel: { inner.cancel() }
            guard !Task.isCancelled, let self, reads[key]?.token == token else { return }
            reads[key] = nil
            if !keepsBeat {
                // Counted from when the read ended, so a slow one isn't followed at once by the next.
                let elapsed = started.duration(to: .now)
                let seconds_ = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                let ended = now.addingTimeInterval(seconds_)
                let answered = if case .success = result { true } else { false }
                let due = pages[key]?.end(at: ended, answered: answered, every: seconds) ?? ended.addingTimeInterval(seconds)
                schedules[key] = Schedule(due: due, interval: seconds, isExact: true)
            }
            let new = (try? result.get()) ?? FlowValue.none
            let changed = latest[key] != new
            latest[key] = new
            if changed { onNewValue?() }
            onScheduleChange?()
        }
        reads[key] = Read(token: token, task: task)
    }
}

extension UserDefaults {
    /// The host's web request switch as a key path, so it can be observed with the block based API. The Objective-C
    /// name is the key itself, which a test pins to `WidgetNetwork.accessKey`.
    @objc(WidgetsNetworkAccess) dynamic var widgetsNetworkAccess: Bool {
        bool(forKey: "WidgetsNetworkAccess")
    }
}

/// Calls back when the host's web request switch changes, even from another process, so a widget waiting on it
/// doesn't wait out its interval. It reads nothing itself.
private final class NetworkSwitchWatcher {
    private var observation: NSKeyValueObservation?
    /// Held here: an observation keeps the object it watches only weakly, and a defaults object that is released
    /// is sent no change from another process.
    private var defaults: UserDefaults?

    @MainActor
    init(suite: String?, changed: @escaping @MainActor () -> Void) {
        defaults = suite.flatMap(UserDefaults.init(suiteName:))
        observation = defaults?.observe(\.widgetsNetworkAccess, options: []) { _, _ in
            Task { @MainActor in changed() }
        }
    }

    func invalidate() {
        observation?.invalidate()
        observation = nil
        defaults = nil
    }
}
