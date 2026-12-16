//
//  HUDAdmissionKeeper.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import CoreGraphics
import NotchCoreUI

/// What the keeper reads besides the host and the session, from source at every refresh while the
/// tap exists (S10 plan §4, §8).
@MainActor
struct HUDSourceReads {
    /// Accessibility trusted and listen access granted, read without prompting.
    var permissions: () -> Bool
    /// "Play feedback when volume is changed", or true when it can't be read.
    var feedbackOn: () -> Bool

    static let none = HUDSourceReads(permissions: { false }, feedbackOn: { true })

    /// The global preference `com.apple.sound.beep.feedback`, read alone; unknown counts as on, so
    /// volume keys pass.
    nonisolated static func readFeedback() -> Bool {
        let value = CFPreferencesCopyValue("com.apple.sound.beep.feedback" as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        return (value as? NSNumber)?.boolValue ?? true
    }
}

/// Keeps the tap's admission current (S10 plan §4). An invalidating input (a raw Space or screen
/// signal, the tray's phase, Quick Search or the Rebrab Bar, the Focus, the lock or screen saver)
/// makes it unknown at once, then recomputes; a refreshing one (the Island's state and Surfaces)
/// only recomputes, so the HUD's own animation never opens a gap. A 20 s timer refreshes while the tap
/// exists. Admission is valid for 30 s, and unknown, which passes, whenever an input can't be read.
/// The generation moves only when the recomputed admission differs from the published one.
@MainActor
final class HUDAdmissionKeeper {
    /// How long admission holds after a refresh, as a backstop.
    static let lifetime: Duration = .seconds(30)
    /// The refresh timer, and the most macOS may delay it.
    static let refreshInterval: TimeInterval = 20
    static let refreshTolerance: TimeInterval = 2

    /// The outcome the generation follows: the display, the Surface, and the Island's own generation
    /// for it, so a change of the Island's topology moves it too (council r3 #7).
    private struct Outcome: Equatable {
        var display: CGDirectDisplayID?
        var surface: String?
        var islandGeneration: Int?
    }

    /// A replacement approved with sound feedback off can no longer handle volume keys.
    var onFeedbackEnabled: () -> Void = { /* Nothing listens yet. */ }
    /// Called when a refresh finds a permission lost.
    var onPermissionLost: () -> Void = { /* Nothing listens yet. */ }
    /// Called after an invalidating input, as for the probe's target.
    var onInvalidate: () -> Void = { /* Nothing listens yet. */ }

    private let store: HUDSnapshotStore
    private let host: HUDHost
    private let reads: HUDSourceReads
    private let now: () -> ContinuousClock.Instant
    private let session: HUDSessionState
    private let isBuiltIn: (CGDirectDisplayID) -> Bool
    private(set) var generation = 0
    /// How many times admission was recomputed, for tests.
    private(set) var refreshCount = 0
    private var published = Outcome()
    private var timer: Timer?
    private var stopInputs: (() -> Void)?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var pendingRecheck: Task<Void, Never>?
    /// Moves at every invalidation. A refresh captures it before its reads, and publishes nothing if
    /// an invalidation came while it read (a re-entrant one included): that one's refresh is newer.
    private var invalidationEpoch = 0

    init(
        store: HUDSnapshotStore,
        host: HUDHost,
        session: HUDSessionState,
        reads: HUDSourceReads = .none,
        now: @escaping () -> ContinuousClock.Instant = { .now },
        isBuiltIn: @escaping (CGDirectDisplayID) -> Bool = { CGDisplayIsBuiltin($0) != 0 }
    ) {
        self.store = store
        self.host = host
        self.session = session
        self.reads = reads
        self.now = now
        self.isBuiltIn = isBuiltIn
    }

    func start() {
        stopInputs = host.observeAdmissionInputs { [weak self] kind in
            switch kind {
            case .invalidate: self?.invalidate()
            case .refresh: self?.refresh()
            }
        }
        session.onChange = { [weak self] in self?.invalidate() }
        session.start()
        // A lock or screen-saver transition could have been missed while the listener was off.
        session.refreshFromSource(tick: true)
        // Space and screen signals come from the app, after the Island has marked its visibility
        // unknown; the keeper's own observer would recompute before that. Wake is its own.
        let token = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.invalidate() }
        }
        observers.append((NSWorkspace.shared.notificationCenter, token))
        refresh()
    }

    func stop() {
        setTimer(running: false)
        stopInputs?()
        stopInputs = nil
        session.stop()
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
        pendingRecheck?.cancel()
        pendingRecheck = nil
        generation += 1
        published = Outcome()
        store.update { $0.admission = .none }
    }

    /// The 20 s refresh exists only while the tap does (S10 plan §4, §12).
    func setTimer(running: Bool) {
        if running, timer == nil {
            let timer = Timer(timeInterval: Self.refreshInterval, repeats: true) { _ in
                MainActor.assumeIsolated { [weak self] in self?.tick() }
            }
            timer.tolerance = Self.refreshTolerance
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else if !running, let timer {
            timer.invalidate()
            self.timer = nil
        }
    }

    var isTimerRunning: Bool {
        timer != nil
    }

    /// The timer's tick: the session's latched notifications are reconciled with its sources first,
    /// then admission is recomputed and the Focus confirmed.
    func tick() {
        session.refreshFromSource(tick: true)
        refresh()
        host.confirmQuiet()
    }

    /// The timer, for a test to fire through its production callback.
    var refreshTimer: Timer? {
        timer
    }

    /// An invalidating input: admission is unknown at once, before any re-check, then recomputed.
    func invalidate() {
        invalidationEpoch += 1
        store.update { $0.admission.validUntil = nil }
        onInvalidate()
        refresh()
    }

    /// Recomputes admission from each input's source, never from cached values. Anything unknown
    /// publishes no admission. While the tap exists, permissions and the feedback setting are read
    /// again too; a lost permission flips the snapshot at once and is reported.
    func refresh() {
        refreshCount += 1
        let epoch = invalidationEpoch
        session.refreshFromSource()
        let display = host.activeDisplay()
        let island = host.islandAdmission(display)
        let allowed = host.quietState() == false && session.allowsHUD
        // An invalidation while this read (the Island's read can call back in): its refresh is newer.
        guard epoch == invalidationEpoch else { return }
        let admitted: (surface: String, generation: Int)? = if case let .admitted(surface, generation) = island, allowed { (surface, generation) } else { nil }
        let surface = admitted?.surface
        // The Island is still rechecking its visibility: look again shortly.
        if island == .unknown { scheduleRecheck() }
        let outcome = Outcome(display: display, surface: surface, islandGeneration: admitted?.generation)
        if outcome != published {
            generation += 1
            published = outcome
        }
        let generation = generation
        let validUntil = surface == nil ? nil : now() + Self.lifetime
        let builtIn = display.map(isBuiltIn) ?? false
        store.update {
            $0.admission = HUDAdmissionSnapshot(display: display, surface: surface, generation: generation, validUntil: validUntil, displayIsBuiltIn: builtIn)
        }
        guard isTimerRunning else { return }
        let permissions = reads.permissions()
        let feedback = reads.feedbackOn()
        let lost = store.snapshot.permissionsGranted && !permissions
        store.update {
            $0.permissionsGranted = permissions
            $0.volumeFeedbackOn = feedback
        }
        if lost {
            onPermissionLost()
        } else if feedback, store.snapshot.guides[.volume] != nil {
            onFeedbackEnabled()
        }
    }

    /// The target a HUD on `display` would be placed under now, for a press whose display moved with
    /// no signal; nil if it wouldn't be seen.
    func admission(on display: CGDirectDisplayID) -> HUDTarget? {
        session.refreshFromSource()
        guard host.quietState() == false, session.allowsHUD, case let .admitted(surface, islandGeneration) = host.islandAdmission(display) else { return nil }
        let outcome = Outcome(display: display, surface: surface, islandGeneration: islandGeneration)
        if outcome != published {
            generation += 1
            published = outcome
        }
        let generation = generation
        let builtIn = isBuiltIn(display)
        store.update {
            $0.admission = HUDAdmissionSnapshot(display: display, surface: surface, generation: generation, validUntil: now() + Self.lifetime, displayIsBuiltIn: builtIn)
        }
        return HUDTarget(display: display, surface: surface, generation: generation)
    }

    /// Whether a HUD on `surface` would be seen now: the session and Quiet the notch allow it, and the
    /// Island admits that Surface on the active display. A failure shows only where this holds,
    /// whatever its part's failure flag says (council r3 #7).
    func canDraw(on surface: String) -> Bool {
        session.refreshFromSource()
        guard host.quietState() == false, session.allowsHUD else { return false }
        guard case let .admitted(current, _) = host.islandAdmission(host.activeDisplay()) else { return false }
        return current == surface
    }

    /// Admission went stale under the writer: it changes for real, so the generation moves.
    func markStale() {
        published = Outcome()
        generation += 1
        let generation = generation
        store.update { $0.admission = HUDAdmissionSnapshot(display: nil, surface: nil, generation: generation, validUntil: nil) }
        refresh()
    }

    private func scheduleRecheck() {
        guard pendingRecheck == nil else { return }
        pendingRecheck = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.pendingRecheck = nil
            self?.refresh()
        }
    }
}
