//
//  SimulatedMac.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit
import ThawModuleTestSupport
@testable import TriggersCore

/// A Mac whose clock, time zone, apps and Rebrab the test drives. It reports as SystemTriggerSources does: readings as a source
/// starts, one timer for the next clock change, and a notice at midnight, on waking and when the clock or calendar changes.
@MainActor
final class SimulatedMac: TriggerSources {
    var report: (@MainActor (_ change: (inout TriggerEnvironment) -> Void) -> Void)?
    let manager: TriggersManager
    let clock = ManualClock()
    let outputs = RecordedOutputs()
    var calendar: Calendar
    /// What the sources were asked for, in order, with nil for each report they made.
    private(set) var log: [SourceNeeds?] = []
    /// How many conditions were asked for their next clock change.
    private(set) var searches = 0
    /// While false, Rebrab is slow to answer and what Triggers sends it waits.
    var isRebrabAnswering = true
    private let searchesEveryTime: Bool
    private let isInRebrab: Bool
    private var disarm: (@MainActor () -> Void)?
    private var answer: Data?
    private var connection = UUID()
    private let incarnation = UUID()
    private let suite = ScratchSuites.name("SimulatedMac")

    /// `isInRebrab` runs Triggers as the app does, sampling only once Rebrab has answered. With `searchesEveryTime` the kept
    /// clock change is forgotten before anything happens, so every reading searches again.
    init(at start: Date, calendar: Calendar, isInRebrab: Bool = false, searchesEveryTime: Bool = false) throws {
        self.calendar = calendar
        self.isInRebrab = isInRebrab
        self.searchesEveryTime = searchesEveryTime
        let wall = clock.triggerClock.now
        clock.wallOffset = start.timeIntervalSince(wall())
        guard let store = UserDefaults(suiteName: suite) else { throw CocoaError(.featureUnsupported) }
        manager = TriggersManager(store: store, now: { wall() })
        manager.clockLook.find = { [unowned self] condition, now, calendar in
            searches += 1
            return condition.nextClockChange(after: now, calendar: calendar)
        }
    }

    var now: Date {
        clock.triggerClock.now()
    }

    var nextClockChange: Date? {
        log.compactMap(\.self).last?.nextClockChange
    }

    func start() {
        begin()
        let ticks = clock.triggerClock
        let timers = TriggerClock(now: ticks.now, continuousNanoseconds: ticks.continuousNanoseconds) { [unowned self] seconds, action in
            ticks.after(seconds) { [weak self] in
                self?.begin()
                action()
            }
        }
        let synchronize: TriggersManager.SyncSender = { [unowned self] wire, desired, eligible in
            guard let pending = wire.decodeSync(from: desired, after: 0), let pair = pending.complete(with: eligible),
                  let empty = try? TriggerHoldSnapshot([]) else { return }
            answer = wire.encodeSyncAck(sequence: 1, revision: pending.revision, desired: pair.desired, retained: empty)
        }
        manager.sendControls = isInRebrab ? { _, _ in } : nil
        manager.start(sources: self, outputs: outputs.outputs, clock: timers, synchronize: isInRebrab ? synchronize : nil)
        setZen(false)
        manager.activeProfileCleared()
        settle()
        notice()
    }

    func shutDown() {
        manager.stop()
        ScratchSuites.remove(suite)
    }

    /// Every change to the Mac or the triggers starts here.
    func begin() {
        if searchesEveryTime {
            manager.clockLook.forget()
        }
    }

    // MARK: Rebrab

    /// Rebrab goes into Zen or out of it. Going in, Triggers stops sampling; coming out, it samples again once answered.
    func setZen(_ isOn: Bool) {
        guard isInRebrab, let wire = wire() else { return }
        begin()
        manager.receivePause(wire, zen: isOn)
    }

    func loseConnection() {
        begin()
        answer = nil
        connection = UUID()
        manager.rearmAwaitingProfileReport()
    }

    /// Rebrab answers what it was sent, and what Triggers sends on hearing that.
    func settle() {
        while isRebrabAnswering, let line = answer {
            answer = nil
            begin()
            manager.receiveAck(line, after: 0)
        }
    }

    func seeIcons(_ value: UInt8) {
        control(.samples(token: manager.controls.token, fingerprints: manager.controls.watch.map { _ in Data(repeating: value, count: 32) }))
    }

    func seeWidth(_ points: Double) {
        guard let token = manager.controls.widthToken else { return }
        control(.width(token: token, points: points))
    }

    private func control(_ command: TriggerControlCommand) {
        guard let wire = manager.currentWire else { return }
        begin()
        manager.receiveControl(command, on: wire, issued: now)
    }

    private func wire() -> TriggerPauseWire? {
        let host = HostIncarnation(pid: 42, startTime: 19, pidVersion: 3)
        return TriggerPauseWire(role: .triggers, incarnation: incarnation, host: host, connectionID: connection, epoch: UUID())
    }

    // MARK: What happens to the Mac

    func send(_ change: (inout TriggerEnvironment) -> Void) {
        guard let report else { return }
        begin()
        log.append(nil)
        report(change)
    }

    func switchApp(to bundleID: String) {
        send { $0.frontmostApp = bundleID }
    }

    /// Time passes awake: timers fire, and each midnight is noticed.
    func pass(_ seconds: TimeInterval) {
        let end = now + seconds
        while let midnight = calendar.dateInterval(of: .day, for: now)?.end, midnight > now, midnight <= end {
            clock.advance(by: midnight.timeIntervalSince(now))
            notice()
        }
        clock.advance(by: end.timeIntervalSince(now))
        settle()
    }

    /// Time passes with no timer firing and nothing noticed until ``notice()``.
    func sleep(_ seconds: TimeInterval) {
        clock.elapseWithoutRunning(by: seconds)
    }

    /// The clock is set by hand, which nothing hears of until ``notice()``.
    func setClock(by seconds: TimeInterval) {
        clock.wallOffset += seconds
    }

    /// The notice macOS gives at midnight, on waking, and after a change of clock, time zone or calendar.
    func notice() {
        send { $0.calendar = calendar }
        arm(for: nextClockChange)
    }

    // MARK: TriggerSources

    func configure(_ needs: SourceNeeds) {
        log.append(needs)
        send { $0.displays = needs.kinds.contains(.displays) ? [.init(id: "1", name: "Built-in", isBuiltIn: true)] : nil }
        arm(for: needs.nextClockChange)
    }

    func requestPermission(_: TriggerPermission) {}

    /// Triggers starts from this Mac's own calendar when it samples again, not from the one the test runs in.
    func refreshPermissions() {
        send { $0.calendar = calendar }
        send { $0.permissions[.location] = .granted }
    }

    func currentPlace() async -> (latitude: Double, longitude: Double)? {
        nil
    }

    private func arm(for date: Date?) {
        disarm?()
        disarm = nil
        guard let date else { return }
        disarm = clock.triggerClock.after(max(0, date.timeIntervalSince(now))) { [weak self] in
            guard let self else { return }
            // The clock was set back while the timer ran.
            if now < date {
                arm(for: date)
            }
            send { _ in }
        }
    }
}
