//
//  NowPlayingFeed.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import Foundation
import Observation
import ThawModuleKit

/// What the Now playing step shows, read from the file Rebrab writes for it (WID-010).
///
/// The module asks Rebrab for the file with `rebrab://watch-now-playing?fields=...` when a reachable Now playing step in
/// an enabled widget needs it, and says it is done with `rebrab://unwatch-now-playing`. It reads the file only when the file
/// names the Rebrab that launched it (process ID and start time), watches the host's Caches **folder** (never the file: an
/// atomic rename gives it a new inode), and never polls. The file is hygiene against same-user code, not a boundary: the
/// text is cleaned again on read, and what is read is only ever shown.
@MainActor
@Observable
final class NowPlayingFeed {
    static let shared = NowPlayingFeed()

    typealias Field = NowPlayingReport.Field

    /// The least time between two requests made again (a purge, no file, or a Rebrab process quitting), measured on the
    /// system's uptime, which a clock change doesn't move.
    static let reaskInterval: TimeInterval = 10

    /// Runs `work` on the main actor after a delay; returns what cancels it. A test drives its own.
    typealias Schedule = @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> () -> Void

    /// The clock the limit is measured on: uptime, which a change of the wall clock doesn't move.
    nonisolated static let liveUptime: @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    static let liveSchedule: Schedule = { delay, work in
        let task = Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            work()
        }
        return { task.cancel() }
    }

    /// What the file says now, nil while there is none to use. Observed, for the editor's caption.
    private(set) var report: NowPlayingReport?

    /// Why Now Playing is off, when the file says it is.
    var offReason: NowPlayingReport.Reason? {
        guard let report, report.state == .off else { return nil }
        return report.reason
    }

    private struct Observer {
        weak var owner: AnyObject?
        let handler: @MainActor () -> Void
    }

    /// Who is told when a read changed what the step shows, by owner: a second `ExternalSources` can't take the first's,
    /// and an owner that is released drops out.
    @ObservationIgnored private var changeObservers: [ObjectIdentifier: Observer] = [:]

    /// Tells `handler` when a read changed what the step shows, for as long as `owner` lives. One handler per owner; the
    /// owner's earlier one is replaced.
    func observeChanges(owner: AnyObject, _ handler: @escaping @MainActor () -> Void) {
        changeObservers[ObjectIdentifier(owner)] = Observer(owner: owner, handler: handler)
    }

    @ObservationIgnored private let host: NowPlayingReport.Host?
    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private let send: (URL) -> Void
    @ObservationIgnored private let uptime: () -> TimeInterval
    @ObservationIgnored private let schedule: Schedule
    @ObservationIgnored private let hostBundleIdentifier: String?
    @ObservationIgnored private let readProcesses: @MainActor () -> Set<RunningApplicationsWatcher.Process>
    /// The fields the enabled widgets need, as last told by the engine. Empty means no watch.
    @ObservationIgnored private(set) var fields: Set<Field> = []
    @ObservationIgnored private var reader: NowPlayingFolderReader?
    /// Bumped whenever the reader is stopped, so a result that arrives after `stop()` counts for nothing.
    @ObservationIgnored private(set) var generation = 0
    @ObservationIgnored private var lastSequence = 0
    /// When the last request was sent, on the uptime clock. Every request stamps it, so a watch just sent counts.
    @ObservationIgnored private var lastAsk: TimeInterval?
    /// Cancels the one trailing re-ask that is waiting, if any.
    @ObservationIgnored private var cancelTrailing: (() -> Void)?
    @ObservationIgnored private(set) var isHostQuitting = false
    @ObservationIgnored private var quittingIncarnation: HostIncarnation?
    /// Whether any request has been sent: only then is there something a dropped request could have lost.
    @ObservationIgnored private var hasAsked = false
    @ObservationIgnored private var eventClient: ModuleEventClient?
    @ObservationIgnored private let shouldConnectEventClient: Bool
    @ObservationIgnored private let eventClientConfiguration: ModuleEventClient.Configuration?
    /// The watch on the host's processes: made when a watch is wanted, stopped when the last widget lets go.
    @ObservationIgnored private(set) var processWatcher: RunningApplicationsWatcher?
    /// Runs in the reader between its failed look for the folder and the source on `~/Library/Caches`; a test makes the
    /// folder come back there.
    @ObservationIgnored var beforeCachesSource: (@Sendable () -> Void)?

    /// - Parameters:
    ///   - host: the Rebrab that launched the module, with its start time; nil for a copy opened by hand, which reads
    ///     nothing and asks for nothing.
    ///   - fileURL: where the host writes, `~/Library/Caches/<host bundle id>/nowPlaying.plist`.
    ///   - send: sends a rebrab:// request to the host, which checks who sent it.
    ///   - uptime: the system's uptime, for the limit on asking again.
    ///   - schedule: runs the one trailing re-ask later.
    ///   - readProcesses: every running process; the feed keeps the host's.
    init(
        host: NowPlayingReport.Host? = NowPlayingFeed.liveHost(),
        hostBundleIdentifier: String? = ModuleLaunchEnvironment.hostBundleIdentifier(),
        fileURL: URL? = ModuleLaunchEnvironment.hostBundleIdentifier().flatMap { NowPlayingReport.fileURL(host: $0) },
        send: ((URL) -> Void)? = nil,
        uptime: @escaping () -> TimeInterval = NowPlayingFeed.liveUptime,
        schedule: @escaping Schedule = NowPlayingFeed.liveSchedule,
        readProcesses: (@MainActor () -> Set<RunningApplicationsWatcher.Process>)? = nil,
        eventClientConfiguration: ModuleEventClient.Configuration? = nil
    ) {
        self.host = host
        self.hostBundleIdentifier = hostBundleIdentifier
        self.fileURL = fileURL
        let link = send == nil ? ModuleHostLink(hostBundleIdentifier: hostBundleIdentifier) : nil
        self.send = send ?? { link?.send($0) }
        self.uptime = uptime
        self.schedule = schedule
        self.readProcesses = readProcesses ?? { RunningApplicationsWatcher.running() }
        self.eventClientConfiguration = eventClientConfiguration
        shouldConnectEventClient = send == nil || eventClientConfiguration != nil
    }

    /// The host this module was launched by, with its start time, read while it runs: once it has ended its start
    /// time can't be read, and the module needs it to delete the file it left.
    nonisolated static func liveHost() -> NowPlayingReport.Host? {
        guard let pid = ModuleHostAddress.hostProcessIdentifier(), let start = ModuleHostLink.Environment.processStartTime(pid) else { return nil }
        return NowPlayingReport.Host(processIdentifier: pid, startTime: start)
    }

    // MARK: What the widgets need

    /// The union of the fields the enabled widgets' reachable Now playing steps use. A change is asked of Rebrab: a watch
    /// with the fields, or an unwatch when there are none. The same set asks nothing, and hiding the items changes nothing.
    func setFields(_ new: Set<Field>) {
        guard new != fields else { return }
        fields = new
        if new.isEmpty {
            stopReading()
            stopWatchingProcesses()
        } else {
            observeHost()
        }
        resend()
    }

    /// The request for the current fields: a watch, or an unwatch when there are none. Nothing is sent without a host or
    /// after the host said it is quitting, since a request to a host that is quitting can start it again. Every request
    /// stamps the time, so the limit on asking again counts from the last one, a first watch included.
    private func resend() {
        guard host != nil, !isHostQuitting else { return }
        guard let url = Self.request(for: fields) else { return }
        hasAsked = true
        lastAsk = uptime()
        send(url)
    }

    /// Rebrab has to be asked again: its folder was purged, a read found no file while fields are wanted, or a Rebrab
    /// process quit. **Bounded and never lost:** it asks now when 10 s have passed since the last request; otherwise it
    /// sets one trailing request for when they have, which looks again before it sends (still wanted, still no report).
    private func needsReask() {
        guard host != nil, !isHostQuitting, !fields.isEmpty else { return }
        let current = uptime()
        if let lastAsk, current - lastAsk < Self.reaskInterval {
            guard cancelTrailing == nil else { return }
            let from = generation
            cancelTrailing = schedule(lastAsk + Self.reaskInterval - current) { [weak self] in
                guard let self else { return }
                cancelTrailing = nil
                guard from == generation, !isHostQuitting, !fields.isEmpty, report == nil else { return }
                resend()
            }
            return
        }
        cancelTrailing?()
        cancelTrailing = nil
        resend()
    }

    nonisolated static func request(for fields: Set<Field>) -> URL? {
        var components = URLComponents()
        components.scheme = "rebrab"
        if fields.isEmpty {
            components.host = NowPlayingReport.unwatchRequest
        } else {
            components.host = NowPlayingReport.watchRequest
            let names = Field.allCases.filter(fields.contains).map(\.rawValue).joined(separator: ",")
            components.percentEncodedQueryItems = [URLQueryItem(name: NowPlayingReport.fieldsParameter, value: names)]
        }
        return components.url
    }

    // MARK: What the step shows

    /// The value of a field. With no report to use the step has no value; with Now Playing running and no track, is
    /// playing reads false.
    func value(for field: Field) -> FlowValue {
        guard fields.contains(field) else { return .none }
        startReadingIfNeeded()
        guard let report else { return .none }
        switch report.state {
        case .off:
            return .none
        case .idle:
            return field == .playing ? .flag(false) : .none
        case .track:
            // A field the report doesn't carry is no value, not an empty text or a false flag.
            switch field {
            case .title: return report.title.map(FlowValue.text) ?? .none
            case .artist: return report.artist.map(FlowValue.text) ?? .none
            case .playing: return report.isPlaying.map(FlowValue.flag) ?? .none
            }
        }
    }

    // MARK: Reading

    private func startReadingIfNeeded() {
        guard reader == nil, !fields.isEmpty, let host, let fileURL else { return }
        generation += 1
        let current = generation
        let reader = NowPlayingFolderReader(fileURL: fileURL, host: host, beforeCachesSource: beforeCachesSource) { [weak self] sequence, report in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.apply(sequence: sequence, report: report, generation: current) }
            }
        }
        self.reader = reader
        reader.start()
    }

    /// Stops the source and every read, as when the items are hidden. The watch stays: a hide is not a step going away.
    func stop() {
        stopReading()
    }

    private func stopReading() {
        cancelTrailing?()
        cancelTrailing = nil
        reader?.stop()
        reader = nil
        generation += 1
        lastSequence = 0
        if report != nil {
            report = nil
        }
    }

    /// A read's result, from the reader's queue, in the order it was read. One that comes from before the last `stop()`, or
    /// that is older than one already shown, is dropped.
    func apply(sequence: Int, report new: NowPlayingReport?, generation from: Int) {
        guard from == generation, sequence > lastSequence else { return }
        lastSequence = sequence
        // No file while fields are wanted: the request may have been dropped, or a cleaner took the file.
        if new == nil { needsReask() }
        guard new != report else { return }
        report = new
        changeObservers = changeObservers.filter { $0.value.owner != nil }
        for observer in changeObservers.values { observer.handler() }
    }

    // MARK: The host

    /// Processes with the host's bundle ID quit. If the host's own process still runs, another one (Rebrab's Settings
    /// process, which can be the one LaunchServices handed the request to) dropped it, so it is asked again. If the host
    /// itself is among those that quit, nothing is sent: a request to a host that has gone can start it again.
    func hostProcessesQuit(_ quit: [pid_t], running: Set<pid_t>) {
        guard hasAsked, let host, !quit.isEmpty, running.contains(host.processIdentifier) else { return }
        needsReask()
    }

    /// Rebrab says it is quitting: nothing more is asked of it.
    func hostIsQuitting(incarnation: HostIncarnation? = nil) {
        isHostQuitting = true
        if let incarnation {
            quittingIncarnation = incarnation
        }
        cancelTrailing?()
        cancelTrailing = nil
    }

    /// Authenticated host socket connected. A new host incarnation clears a prior host's quit latch.
    func hostDidConnect(incarnation: HostIncarnation) {
        if incarnation != quittingIncarnation {
            isHostQuitting = false
        }
    }

    /// Processes an authenticated host event on the read-only Widgets channel.
    func handleHostEvent(_ event: ModuleHostEvent, from incarnation: HostIncarnation) {
        if case .hostQuitting = event {
            hostIsQuitting(incarnation: incarnation)
        }
    }

    /// The host ended, however it did: the module deletes a file that names it, so a crash or a kill leaves none once the
    /// module has exited. A file that names another host is left. This runs on the main thread, as the host's end handler
    /// does: one `lstat` and one small read, on a file in the host's own folder; the reader's queue isn't waited on.
    func hostEnded() {
        eventClient?.stop()
        eventClient = nil
        guard let host, let fileURL else { return }
        NowPlayingReport.removeOwn(at: fileURL, host: host)
    }

    /// Starts the authenticated read-only quit client (once) and the watch on the host's processes (while a watch is wanted).
    private func observeHost() {
        guard let host, let bundle = hostBundleIdentifier else { return }
        if shouldConnectEventClient, eventClient == nil {
            let config = eventClientConfiguration ?? ModuleEventClient.Configuration(
                role: .widgets,
                hostBundleIdentifier: bundle,
                hostProcessIdentifier: host.processIdentifier
            )
            let client = ModuleEventClient(
                configuration: config,
                onConnected: { [weak self] incarnation in
                    self?.hostDidConnect(incarnation: incarnation)
                },
                onEvent: { [weak self] event, incarnation in
                    self?.handleHostEvent(event, from: incarnation)
                }
            )
            client.start()
            eventClient = client
        }
        startWatchingProcesses(bundle: bundle)
    }

    /// LSUIElement apps like this module hear no NSWorkspace quit notification, so the running list is watched, as
    /// `RunningApplicationsWatcher` does, filtered to the host's bundle ID.
    private func startWatchingProcesses(bundle: String) {
        guard processWatcher == nil else { return }
        let read = readProcesses
        let hostProcesses: @MainActor () -> Set<RunningApplicationsWatcher.Process> = { read().filter { $0.bundleIdentifier == bundle } }
        let watcher = RunningApplicationsWatcher(read: hostProcesses) { [weak self] _, quit in
            self?.hostProcessesQuit(quit.map(\.pid), running: Set(hostProcesses().map(\.pid)))
        }
        watcher.start()
        processWatcher = watcher
    }

    private func stopWatchingProcesses() {
        processWatcher?.stop()
        processWatcher = nil
    }

    isolated deinit {
        cancelTrailing?()
        reader?.stop()
        eventClient?.stop()
        processWatcher?.stop()
    }
}

/// What the editor says about the step, in the words Rebrab's Settings uses. Text only: the module has no Try again.
enum NowPlayingCaption {
    static var editor: String {
        String(localized: "Shows what is playing, while Now Playing is on in Rebrab Settings › Notch. A title can come from a web page, a private window included.")
    }

    static func off(_ reason: NowPlayingReport.Reason) -> String {
        switch reason {
        case .moduleOff: String(localized: "Now Playing is off. Turn it on in Rebrab Settings › Notch.")
        case .suiteOff: String(localized: "The notch is off. Turn it on in Rebrab Settings › Notch.")
        case .keptOffAfterCrash: String(localized: "Turned off after a crash. Try again in Rebrab Settings › Notch.")
        }
    }
}
