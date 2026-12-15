//
//  TriggerQuit.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import Foundation
import ThawModuleKit
import TriggersCore

/// Wait briefly for an overlapping host quit, then keep the original socket open for the restore.
/// Any newer profile event either confirms the switch or supersedes its ownership token.
@MainActor
final class TriggerQuit {
    private let clock: TriggerClock
    private var cancelTimer: (@MainActor () -> Void)?
    private var reply: (@MainActor () -> Void)?

    init(clock: TriggerClock = .live) {
        self.clock = clock
    }

    var isPending: Bool { reply != nil }

    func begin(
        _ restore: TriggerQuitRestore,
        isCurrent: @escaping @MainActor (TriggerPauseWire) -> Bool,
        send: @escaping @MainActor (URL) -> Void,
        reply: @escaping @MainActor () -> Void
    ) {
        guard !isPending else { return }
        self.reply = reply
        cancelTimer = clock.after(0.3) { [weak self] in
            guard let self, self.isPending else { return }
            guard isCurrent(restore.wire) else { return self.finish() }
            self.cancelTimer = self.clock.after(2) { [weak self] in self?.finish() }
            send(restore.url)
        }
    }

    func finish() {
        guard let reply else { return }
        self.reply = nil
        cancelTimer?()
        cancelTimer = nil
        reply()
    }
}
