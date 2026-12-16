//
//  AudioOutputController.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreAudio
import Foundation
import NotchCoreUI
import Observation

/// What the Audio Output module knows and does while it runs: the current output and its
/// kind (NS-AUD-004), the outputs to pick from, and the current one's volume (NS-AUD-003).
///
/// Every CoreAudio call runs on the system's serial queue, off the main thread. Results come
/// back as snapshots and are applied on the main actor only if nothing newer has started
/// since (a later event, or `stop()`): each carries the generation it was asked in. Past the
/// first read, everything is read again only when a listener reports the outputs changed or a
/// switch or volume write fails. A volume change, and the end of a run of volume writes, read
/// only the volume. Nothing is polled.
@MainActor
@Observable
public final class AudioOutputController {
    /// The key of the brief ear activity shown when the output changes.
    public static let routeActivity = "route"
    /// How long that activity shows.
    public static let routeActivityDuration: TimeInterval = 3

    public internal(set) var current: AudioOutputDevice?
    public internal(set) var outputs: [AudioOutputDevice] = []
    public internal(set) var volume: AudioOutputVolumeState = .none

    @ObservationIgnored let system: any AudioOutputSystem
    @ObservationIgnored let context: NotchModuleContext
    @ObservationIgnored private(set) var isRunning = false
    /// Bumped by `start()`, `stop()` and every request, so a result from an older one is dropped.
    @ObservationIgnored private var generation = 0
    /// The volume to write next, and whether a write is under way: at most one runs, and only
    /// the latest waits.
    @ObservationIgnored private var pendingVolume: (level: Float, device: AudioObjectID)?
    @ObservationIgnored private var isWritingVolume = false
    /// The run whose listeners are current: events from an earlier run are dropped.
    @ObservationIgnored private var observing = 0
    /// Whether this run has applied its first state; nothing is announced before.
    @ObservationIgnored private var hasRead = false

    public init(system: any AudioOutputSystem, context: NotchModuleContext) {
        self.system = system
        self.context = context
    }

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        hasRead = false
        let ask = next()
        observing = ask
        let system = system
        system.queue.async { [weak self] in
            system.observe { change in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.changed(change, in: ask) } }
            }
            let state = system.state()
            system.watch(device: state.current?.id)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.apply(state, asked: ask, announcing: false) } }
        }
    }

    /// Stops listening and forgets everything, so a later `start()` reads and watches afresh.
    public func stop() {
        guard isRunning else { return }
        isRunning = false
        _ = next()
        observing = 0
        pendingVolume = nil
        let system = system
        system.queue.async { system.stopObserving() }
        current = nil
        outputs = []
        volume = .none
        context.end(key: Self.routeActivity)
    }

    /// Makes `device` the default output, if it's still one to choose.
    public func select(_ device: AudioOutputDevice) {
        guard isRunning, device.id != current?.id, outputs.contains(where: { $0.id == device.id }) else { return }
        let ask = next()
        let system = system
        system.queue.async { [weak self] in
            let took = system.setDefaultOutput(device.id)
            // Read again either way: a device that vanished leaves the list.
            let state = system.state()
            system.watch(device: state.current?.id)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.selected(device, took: took, state: state, asked: ask) } }
        }
    }

    /// Sets the current output's volume, kept within 0 to 1; above 0 it unmutes. Writes are
    /// coalesced: one at a time, and only the latest level waits. With `device`, as a drag
    /// passes the device it began on, nothing is set once the output is another. Returns
    /// whether the level was taken.
    @discardableResult
    public func setVolume(_ value: Float, on device: AudioObjectID? = nil) -> Bool {
        guard isRunning, volume.canSet, let current, device == nil || device == current.id else { return false }
        let level = AudioOutputVolume.clamp(value)
        volume.level = level
        pendingVolume = (level, current.id)
        writeNextVolume()
        return true
    }

    // MARK: Results

    private func selected(_ device: AudioOutputDevice, took: Bool, state: AudioOutputState, asked: Int) {
        if !took {
            context.log(.warning, "CoreAudio didn't take \(device.kind.labelResource.key) as the output")
        }
        apply(state, asked: asked, announcing: true)
    }

    private func next() -> Int {
        generation += 1
        return generation
    }

    private func changed(_ change: AudioOutputChange, in observation: Int) {
        // Only changes seen by this run's listeners.
        guard isRunning, observation == observing else { return }
        switch change {
        case .devices: refreshAll()
        case .volume: refreshVolume()
        }
    }

    func refreshAll() {
        guard isRunning else { return }
        let ask = next()
        let system = system
        system.queue.async { [weak self] in
            let state = system.state()
            system.watch(device: state.current?.id)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.apply(state, asked: ask, announcing: true) } }
        }
    }

    private func refreshVolume() {
        guard isRunning, let device = current?.id else { return }
        let ask = generation
        let system = system
        system.queue.async { [weak self] in
            let state = system.volumeState(of: device)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.applyVolume(state, of: device, asked: ask) } }
        }
    }

    private func applyVolume(_ state: AudioOutputVolumeState, of device: AudioObjectID, asked: Int) {
        guard isRunning, asked == generation, current?.id == device else { return }
        // A write still to come would only be undone by this echo.
        guard pendingVolume == nil, !isWritingVolume else { return }
        if volume != state {
            volume = state
        }
    }

    private func writeNextVolume() {
        guard !isWritingVolume, let write = pendingVolume else { return }
        pendingVolume = nil
        isWritingVolume = true
        // Unmute only where mute can be set; a device without a settable mute keeps its own.
        let unmute = volume.isMuted && volume.canSetMute && write.level > 0
        let system = system
        system.queue.async { [weak self] in
            let took = system.setVolume(write.level, of: write.device)
            let unmuted = took && unmute ? system.setMuted(false, of: write.device) : false
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.volumeWritten(took: took, triedUnmute: took && unmute, unmuted: unmuted, device: write.device) }
            }
        }
    }

    private func volumeWritten(took: Bool, triedUnmute: Bool, unmuted: Bool, device: AudioObjectID) {
        isWritingVolume = false
        guard isRunning else { return }
        if !took {
            context.log(.warning, "CoreAudio didn't take the volume")
            // The device may be gone: read it all again.
            refreshAll()
        } else if triedUnmute, !unmuted {
            // The level took; only the unmute didn't. That isn't a vanished device.
            context.log(.warning, "CoreAudio didn't unmute the output")
        } else if unmuted, current?.id == device {
            volume.isMuted = false
        }
        writeNextVolume()
        // The last write done: read the volume once, so what shows is what the device has.
        if pendingVolume == nil, !isWritingVolume {
            refreshVolume()
        }
    }

    /// Applies a snapshot asked for as `asked`, if nothing newer has been asked since. Each
    /// property is set only when it changed, so the views redraw only for a real change. A
    /// new output, or the same device turned into another kind (headphones plugged in),
    /// shows briefly in the ear when `announcing`.
    func apply(_ state: AudioOutputState, asked: Int, announcing: Bool) {
        guard isRunning, asked == generation else { return }
        let previous = current
        let firstRead = !hasRead
        hasRead = true
        if outputs != state.outputs {
            outputs = state.outputs
        }
        if current != state.current {
            current = state.current
        }
        if previous?.id != state.current?.id {
            // Another device: its own volume, and a level meant for the old one isn't written.
            pendingVolume = nil
            if volume != state.volume {
                volume = state.volume
            }
        } else if volume != state.volume, pendingVolume == nil, !isWritingVolume {
            volume = state.volume
        }
        guard let now = state.current else {
            context.end(key: Self.routeActivity)
            return
        }
        // Not for the first state a run reads, whatever asked for it.
        if announcing, !firstRead, previous?.id != now.id || previous?.kind != now.kind {
            let time = context.now
            context.publish(Activity(
                id: context.activityID(Self.routeActivity),
                priority: 20,
                interruption: .passive,
                lanes: [.trailing, .center],
                createdAt: time,
                expiresAt: time.addingTimeInterval(Self.routeActivityDuration)
            ))
        }
    }
}
