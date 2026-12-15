//
//  RebrabSectionController+Overflow.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import CoreGraphics
import MenuBarControlCore
import MenuBarModel

/// macOS's own overflow, as the section controller reports it (M2 S3). It reads only caches on the main actor: the
/// store's bar read where it speaks for the display, else the chevron probe's memo (NativeOverflowSignals). A recent
/// failed or empty read counts as known (the bar is empty or hidden), so the probe answers. Without a cached read that
/// answers for the display, the memo is no answer when the store's last good read (lastStampedRead), however old, ended
/// at or after the memo's walk started, covers the display and disagrees with it (probeAnswer, #306): the look keeps
/// what it reported and warms. A memo newer than that read is used as it is, even one that repeats older evidence
/// (#313), so #306's flash can still follow it, for a warm and a hold. When the read or the memo is missing it warms
/// them off the main actor, at most once a second per display, and looks again; that look never warms. Observations are kept per display, and dropped when the displays change, MenuBarAgent restarts, or Rebrab
/// stands down. A change of activity is reported once it has held for NativeOverflowFilter.hold; a pending one is
/// rechecked at the later of `since + hold` and 250 ms on. A recheck schedules no other, and a warm whose look still
/// can't tell schedules none either, so nothing repeats until something else looks. The context hears of every change
/// of what is reported (nativeOverflowDidChange), and of every drop (nativeOverflowWasReset).
extension RebrabSectionController {
    /// What the overflow answer keeps between looks. Each controller keeps its own (`overflowObservations`), so one
    /// built by another test, or left over from one, never shares or resets it (#217).
    struct OverflowObservations {
        var filters: [CGDirectDisplayID: NativeOverflowFilter] = [:]
        /// The displays and the MenuBarAgent process the filters were kept under.
        var displays: Set<CGDirectDisplayID> = []
        var agentPID: Int32?
        var warming: Set<CGDirectDisplayID> = []
        var lastWarm: [CGDirectDisplayID: ContinuousClock.Instant] = [:]
        var rechecks: [CGDirectDisplayID: Task<Void, Never>] = [:]
        /// The last invalidation the presence told this controller of (a display change, an engine reset): evidence that began
        /// before it answers nothing.
        var evidenceFloor: ContinuousClock.Instant?
    }

    /// The least time between two warms of one display, and between a look and the recheck it schedules.
    /// Tests shorten it.
    static var warmInterval: Duration = .seconds(1)
    static let recheckFloor: Duration = .milliseconds(250)

    private static let overflowLog = DiagLog(category: "NativeOverflow")

    func isNativeOverflowActive(on displayID: CGDirectDisplayID) -> Bool {
        filteredOverflowState(on: displayID).isActive
    }

    func nativeOverflowControlBounds(on displayID: CGDirectDisplayID) -> [CGRect] {
        filteredOverflowState(on: displayID).controls
    }

    func filteredOverflowState(on displayID: CGDirectDisplayID) -> NativeOverflow.State {
        lookAtOverflow(on: displayID, mayWarm: true, mayRecheck: true)
    }

    private func lookAtOverflow(on displayID: CGDirectDisplayID, mayWarm: Bool, mayRecheck: Bool) -> NativeOverflow.State {
        // Stood down (or hiding otherwise unavailable): nothing is known, and nothing kept is trusted later.
        guard hider.unavailableReason == nil else {
            overflowAvailabilityChanged()
            return .unknown
        }
        // A reset this look detects (a new MenuBarAgent, a changed set of displays) comes first, and advances the floor before any
        // evidence is chosen, so nothing from before it is used by this look, a retry or a later one.
        let stamped = NativeOverflowSignals.stampedBarRead()
        let observedPID: Int32? = if case let .read(snapshot)? = stamped?.read { snapshot.agentPID } else { nil }
        if dropOverflowObservationsIfStale(agentPID: observedPID) { context?.nativeOverflowWasReset() }
        let floor = overflowObservations.evidenceFloor
        let cached = stamped.flatMap { Self.isFresh($0.startedAt, since: floor) ? $0.read : nil }
        let read: MenuBarSnapshot? = if case let .read(snapshot)? = cached { snapshot } else { nil }
        let bounds = CGDisplayBounds(displayID)
        // A cached read that answers for the display decides, and the memo stands beside it; without one, a newer read that
        // disagrees overrides the memo (probeAnswer). The warm goes by the probe after that.
        let memo = NativeOverflowSignals.probe(displayID).flatMap { Self.isFresh($0.readAt, since: floor) ? $0 : nil }
        let answers = read.flatMap { NativeOverflow.state(of: $0, on: bounds) } != nil
        let probe = answers ? memo?.reading : NativeOverflowSignals.probeAnswer(memo, lastRead: NativeOverflowSignals.lastStampedRead(), on: bounds)
        let observed = NativeOverflowSignals.state(on: bounds, barRead: read, probe: probe)
        if mayWarm, cached == nil || probe == nil { warmOverflow(on: displayID) }
        var filter = overflowObservations.filters[displayID] ?? NativeOverflowFilter()
        let before = filter.reported
        let reported = filter.report(observed, at: .now)
        overflowObservations.filters[displayID] = filter
        // A warm's own look that still can't tell has nothing to wait for: no recheck, until something else looks.
        if mayRecheck, let pending = filter.pending, mayWarm || observed != .unknown {
            recheckOverflow(on: displayID, at: max(pending.since + NativeOverflowFilter.hold, .now + Self.recheckFloor))
        }
        if before != reported {
            Self.overflowLog.info("macOS overflow on display \(displayID): \(reported.isActive ? "active" : reported == .unknown ? "unknown" : "inactive") (\(read != nil ? "bar read" : "probe"))")
            context?.nativeOverflowDidChange()
        }
        return reported
    }

    /// Whether evidence that began at `started` was taken at or after the last invalidation (`floor`); with none, all is fresh.
    static func isFresh(_ started: ContinuousClock.Instant?, since floor: ContinuousClock.Instant?) -> Bool {
        guard let floor else { return true }
        return started.map { $0 >= floor } ?? false
    }

    /// The presence's word that everything before `floor` is stale (a display change, an engine reset): the kept filters go, and
    /// only a bar read or a probe that began at or after `floor` answers again. Once per invalidation.
    func discardOverflowEvidence(before floor: ContinuousClock.Instant) {
        guard overflowObservations.evidenceFloor.map({ $0 < floor }) ?? true else { return }
        resetOverflowObservations(displays: Set(NSScreen.screens.map(\.displayID)), agentPID: overflowObservations.agentPID)
        overflowObservations.evidenceFloor = floor
    }

    /// Drops every kept observation when the displays changed or MenuBarAgent restarted (another process drew the
    /// read). True when it moved the floor (not the first look), kept filters or none.
    private func dropOverflowObservationsIfStale(agentPID: Int32?) -> Bool {
        let displays = Set(NSScreen.screens.map(\.displayID))
        let agentChanged = agentPID != nil && overflowObservations.agentPID != nil && agentPID != overflowObservations.agentPID
        if displays != overflowObservations.displays || agentChanged {
            // The first look of a controller kept nothing under other displays or another agent.
            let isFirstLook = overflowObservations.displays.isEmpty && overflowObservations.agentPID == nil
            resetOverflowObservations(displays: displays, agentPID: agentPID ?? overflowObservations.agentPID)
            if !isFirstLook { overflowObservations.evidenceFloor = .now }
            // A floor that moved is an invalidation, kept filters or none: the presence is told, and a new chevron generation starts.
            return !isFirstLook
        }
        if let agentPID { overflowObservations.agentPID = agentPID }
        return false
    }

    /// Drops the filters and the rechecks; a warm in flight, and when each display last warmed, are kept, so a reset
    /// doesn't let a second warm past the rate limit.
    private func resetOverflowObservations(displays: Set<CGDirectDisplayID>, agentPID: Int32?) {
        overflowObservations.rechecks.values.forEach { $0.cancel() }
        let warming = overflowObservations.warming, lastWarm = overflowObservations.lastWarm
        let floor = overflowObservations.evidenceFloor
        overflowObservations = OverflowObservations(displays: displays, agentPID: agentPID, warming: warming, lastWarm: lastWarm, evidenceFloor: floor)
    }

    /// Hiding became unavailable (a stand-down): what was kept is dropped, and the context hears of it at once, so the
    /// presence (an open Rebrab Bar's listing included) clears without waiting for a look.
    func overflowAvailabilityChanged() {
        guard hider.unavailableReason != nil,
              !overflowObservations.filters.isEmpty || !overflowObservations.rechecks.isEmpty
        else { return }
        resetOverflowObservations(displays: [], agentPID: nil)
        context?.nativeOverflowWasReset()
    }

    /// Reads what the answer for displayID is owed, off the main actor, at most once per warmInterval, then looks
    /// again without warming.
    private func warmOverflow(on displayID: CGDirectDisplayID) {
        let now = ContinuousClock.now
        if let last = overflowObservations.lastWarm[displayID], last.duration(to: now) < Self.warmInterval { return }
        guard overflowObservations.warming.insert(displayID).inserted else { return }
        overflowObservations.lastWarm[displayID] = now
        Self.overflowLog.debug("warming display \(displayID)")
        Task { [weak self] in
            await NativeOverflowSignals.warm(displayID)
            self?.overflowObservations.warming.remove(displayID)
            _ = self?.lookAtOverflow(on: displayID, mayWarm: false, mayRecheck: true)
        }
    }

    /// Looks again at deadline, when a pending flip has held, so the rebalance and the presence follow without another
    /// trigger. The look may warm, but schedules no other recheck: if it still can't tell, the warm's own look does.
    private func recheckOverflow(on displayID: CGDirectDisplayID, at deadline: ContinuousClock.Instant) {
        guard overflowObservations.rechecks[displayID] == nil else { return }
        overflowObservations.rechecks[displayID] = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.overflowObservations.rechecks[displayID] = nil
            _ = self?.lookAtOverflow(on: displayID, mayWarm: true, mayRecheck: false)
        }
    }
}
