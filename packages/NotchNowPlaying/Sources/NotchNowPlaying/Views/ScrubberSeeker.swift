//
//  ScrubberSeeker.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import Observation

/// Holds the render and edit behind a drag or a run of keyboard and VoiceOver steps.
@MainActor
@Observable
final class ScrubberSeeker {
    struct Render {
        let target: NowPlayingSeekTarget?
        var position: Double
        let duration: Double
    }

    private struct Edit {
        let id: UInt64
        let pointer: UUID?
        let target: NowPlayingSeekTarget
        let value: Double
    }

    private var drag: (id: UUID, render: Render)?
    private var edit: Edit?
    var dragged: Double? { edit?.value }
    var activePointer: UUID? { drag?.id }
    var isDragging: Bool { activePointer != nil }
    @ObservationIgnored private var nextID: UInt64 = 0
    @ObservationIgnored private var settling: Task<Void, Never>?
    @ObservationIgnored private let settle: Duration
    @ObservationIgnored private let currentTarget: @MainActor () -> NowPlayingSeekTarget?
    @ObservationIgnored private let seek: @MainActor (Double, NowPlayingSeekTarget) async -> Void

    init(
        settle: Duration,
        currentTarget: @escaping @MainActor () -> NowPlayingSeekTarget?,
        seek: @escaping @MainActor (Double, NowPlayingSeekTarget) async -> Void
    ) {
        self.settle = settle
        self.currentTarget = currentTarget
        self.seek = seek
    }

    static func wired(to controller: NowPlayingController, settle: Duration) -> ScrubberSeeker {
        ScrubberSeeker(
            settle: settle,
            currentTarget: { [weak controller] in controller?.currentSeekTarget },
            seek: { [weak controller] in await controller?.seek(to: $0, for: $1) }
        )
    }

    func render(position: Double, duration: Double) -> Render {
        var rendered = drag?.render ?? Render(target: currentTarget(), position: position, duration: duration)
        if let edit, edit.target == rendered.target {
            rendered.position = NowPlayingTrack.clamp(edit.value, to: 0 ... max(rendered.duration, 1))
        }
        return rendered
    }

    func valueSet(_ value: Double, rendered: Render, pointer: UUID? = nil) {
        guard let target = rendered.target else { return }
        if let drag {
            guard pointer == drag.id, target == drag.render.target else { return }
        } else if target != currentTarget() {
            // The incoming step still used the old render's position.
            cancel()
            return
        }
        nextID &+= 1
        let next = Edit(id: nextID, pointer: pointer, target: target, value: value)
        edit = next
        settling?.cancel()
        settling = nil
        guard pointer == nil else { return }
        settling = Task { [weak self, settle] in
            guard (try? await Task.sleep(for: settle)) != nil, let self, !Task.isCancelled else { return }
            settling = nil
            send(next)
        }
    }

    func editingChanged(_ editing: Bool, rendered: Render, pointer: UUID) {
        if editing {
            guard drag == nil else { return }
            drag = (pointer, rendered)
            settling?.cancel()
            settling = nil
            if edit?.pointer != pointer || edit?.target != rendered.target { edit = nil }
        } else {
            guard let active = drag, active.id == pointer else { return }
            drag = nil
            if let edit, edit.target == active.render.target { send(edit) }
        }
    }

    /// Drop edits still waiting to settle. A seek released as the view closes keeps running.
    func cancel() {
        settling?.cancel()
        settling = nil
        edit = nil
        drag = nil
    }

    private func send(_ sent: Edit) {
        Task.immediate { [weak self, seek] in
            await seek(sent.value, sent.target)
            guard let self, !isDragging, edit?.id == sent.id else { return }
            edit = nil
        }
    }
}
