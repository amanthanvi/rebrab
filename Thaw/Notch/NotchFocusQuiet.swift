//
//  NotchFocusQuiet.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppIntents
import Combine
import Foundation
import Observation

/// Whether the active Focus quiets the notch (ADR 0016 §2). Rebrab's Focus filter has a
/// "Quiet the notch" switch, set in each Focus; while a Focus with it on is active, only
/// critical activities show.
///
/// Any process can post the Focus filter notifications, so they only wake a read of the
/// system's own Focus filter state, as the profile switch does (`FocusFilterSignal`). A read
/// that fails leaves `isQuiet` as it was.
///
/// `state` is stricter, for the HUDs (S10 plan §4): it is known only from a fresh, successful
/// read, and unknown from the start, after a failed read, from a Focus filter notification until
/// the read it wakes answers, and when a confirming read finds the state changed with no
/// notification. A HUD treats unknown as quiet, so its key goes to macOS.
@MainActor
@Observable
final class NotchFocusQuiet {
    /// Whether the active Focus filter quiets the notch: false when no Focus filter is
    /// active. Throws when the system can't be read.
    @ObservationIgnored let read: @Sendable () async throws -> Bool
    /// Called on the main actor when `isQuiet` changes while listening.
    @ObservationIgnored var onChange: (Bool) -> Void = { _ in }
    private(set) var isQuiet = false
    /// What the HUDs may rely on; see the type's notes.
    private(set) var state = State.unknown {
        didSet {
            if state != oldValue { onStateChange() }
        }
    }

    /// Called on the main actor whenever `state` changes, so the HUDs' admission follows at once.
    @ObservationIgnored var onStateChange: () -> Void = { /* Nothing listens. */ }
    @ObservationIgnored private var listening: AnyCancellable?
    /// Bumped by each read and by `stop()`, so an older read's answer is dropped.
    @ObservationIgnored private var generation = 0

    enum State: Equatable {
        case unknown
        case known(quiet: Bool)
    }

    init(read: @escaping @Sendable () async throws -> Bool = NotchFocusQuiet.systemRead) {
        self.read = read
    }

    /// The system's answer: the active Focus filter's switch.
    nonisolated static func systemRead() async throws -> Bool {
        try await quiet { try await ThawFocusFilter.current.quietsNotch }
    }

    /// The system reports no active Focus filter as notFound: not quiet. Any other error is a
    /// failed read.
    nonisolated static func quiet(reading read: () async throws -> Bool) async throws -> Bool {
        do {
            return try await read()
        } catch SetFocusFilterIntentError.notFound {
            return false
        }
    }

    /// Listens for the Focus filter's notifications and reads the state once now.
    func start() {
        guard listening == nil else { return }
        let center = DistributedNotificationCenter.default()
        let signals = center.publisher(for: Self.activated).merge(with: center.publisher(for: Self.deactivated))
        // The raw notification makes the state unknown at once, before the debounced read.
        listening = signals
            .receive(on: DispatchQueue.main)
            .handleEvents(receiveOutput: { [weak self] _ in
                MainActor.assumeIsolated { self?.focusSignalled() }
            })
            .debounce(for: .seconds(0.5), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in await self?.refresh() }
            }
        Task { [weak self] in await self?.refresh() }
    }

    /// Stops listening and forgets the state, so a later start reads it afresh.
    func stop() {
        listening = nil
        generation += 1
        isQuiet = false
        state = .unknown
    }

    /// A Focus filter notification arrived: the state is unknown until the read it wakes answers.
    func focusSignalled() {
        guard listening != nil else { return }
        generation += 1
        state = .unknown
    }

    /// Reads the system's state and reports a change. Only while listening, and only the
    /// latest read's answer.
    func refresh() async {
        generation += 1
        let ask = generation
        guard let quiet = await answer(to: ask) else { return }
        state = .known(quiet: quiet)
        guard quiet != isQuiet else { return }
        isQuiet = quiet
        onChange(quiet)
    }

    /// A confirming read, as the HUDs' admission timer asks for: the known state stands while it
    /// runs. An answer that differs makes it unknown at once, since it changed without a
    /// notification, and a fresh read settles it.
    func confirm() async {
        let ask = generation
        guard let quiet = await answer(to: ask) else { return }
        if state == .known(quiet: quiet) { return }
        state = .unknown
        await refresh()
    }

    /// The system's answer to the read numbered ask, or nil when it was overtaken or failed. A failed read that is still
    /// the current one leaves the state unknown.
    private func answer(to ask: Int) async -> Bool? {
        let quiet: Bool
        do {
            quiet = try await read()
        } catch {
            if ask == generation, listening != nil { state = .unknown }
            return nil
        }
        guard ask == generation, listening != nil else { return nil }
        return quiet
    }

    // The Focus filter posts one of these on every change; the profile switch listens too.
    static let activated = Notification.Name("com.amanthanvi.rebrab.focusFilterActivated")
    static let deactivated = Notification.Name("com.amanthanvi.rebrab.focusFilterDeactivated")
}
