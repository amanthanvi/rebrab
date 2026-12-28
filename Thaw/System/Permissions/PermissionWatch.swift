//
//  PermissionWatch.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import AppKit
import ApplicationServices
import Combine
import CoreGraphics
import MenuBarModel
import NotchCore
import ThawCapture

/// The one reader of Accessibility and Screen Recording after launch (ONB-016). Each Permission polls only until its
/// first grant, and startup stops those polls, so without this a grant turned off while Rebrab runs goes unseen.
///
/// Reading never asks: the two reads below are the only system calls, both preflight-only (`Read.live`). Nothing on
/// this path requests a permission, probes ScreenCaptureKit or opens System Settings; a source scan holds it to that.
///
/// - Accessibility is read on every trigger: the 10 s idle-gated tick (and on resume), macOS's Accessibility list
///   changing (after its settle), the app finding it gone (AccessibilityTrustSignal.lost), the app becoming active,
///   and a read the settings process asks for.
/// - Screen Recording is read on the tick only while granted; while not, only on activation, resume and an asked-for
///   read. A revocation counts only when the preflight that read true reads false twice, a second apart: a grant the
///   ScreenCaptureKit probe established while the preflight still lags it is never taken back. A capture the person
///   refused (ScreenCapture.noteCaptureFailure) counts too. A regain while running leaves the grant pending a relaunch.
///   While the grant is steady (isSteady) the preflight runs off the main thread, since macOS checks a granted app's
///   signature again at every read. It only ever says that nothing changed: for any other answer the main actor reads
///   again and decides, as it does whenever the grant isn't steady.
///
/// Owners hear transitions only, through transitions(); nothing is sent for the state at startup.
@MainActor
@Observable
final class PermissionWatch {
    enum Grant: Hashable, Sendable {
        case accessibility
        case screenRecording
    }

    struct Transition: Equatable, Sendable {
        var grant: Grant
        var granted: Bool
    }

    /// The system reads: the only two, both preflight-only. Tests stand in their own.
    struct Read {
        var accessibility: () -> Bool
        var screenRecordingPreflight: () -> Bool
        /// The same preflight off the main thread, for a steady grant. Without one, every read is the one above.
        var steadyPreflight: (@concurrent @Sendable () async -> Bool)?

        static let live = Read(
            accessibility: { AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": false] as CFDictionary) },
            screenRecordingPreflight: { CGPreflightScreenCaptureAccess() },
            steadyPreflight: { CGPreflightScreenCaptureAccess() }
        )
    }

    /// ThawCapture's side of a verdict. Tests record instead.
    struct Capture {
        var adoptCache: (Bool) -> Void
        var notePreflightSeenTrue: () -> Void
        var retireAll: () -> Void

        static let live = Capture(
            adoptCache: { ScreenCapture.adoptCachedScreenRecordingPermission($0) },
            notePreflightSeenTrue: { ScreenCapture.notePreflightSeenTrue() },
            retireAll: { ScreenCapture.retireAllForRevocation() }
        )
    }

    static let interval: TimeInterval = 10
    /// How long after a first false preflight the second read confirms a revocation.
    static let confirmDelay: Duration = .seconds(1)

    /// The grants that were there and went while Rebrab ran.
    private(set) var lostWhileRunning: Set<Grant> = []
    /// Screen Recording came back while Rebrab ran: captures may need a relaunch to work again.
    private(set) var screenRecordingPendingRelaunch = false
    /// Accessibility came back, but apps still refuse this process: a relaunch asks them again.
    var regainNeedsRelaunch = false

    /// Weak: AppPermissions owns this watch.
    @ObservationIgnored private weak var permissions: AppPermissions?
    @ObservationIgnored private let read: Read
    @ObservationIgnored private let capture: Capture
    @ObservationIgnored private let sleep: @MainActor (Duration) async -> Void
    @ObservationIgnored private let trustChanged: () -> Void
    @ObservationIgnored var accessibilityRead: ((_ trusted: Bool, _ changed: Bool) -> Void)?
    @ObservationIgnored private var lastPreflight: Bool? {
        didSet { steadyReadIsNewest = false }
    }

    /// Independent Accessibility baseline so a direct refresh of the permissions state cannot swallow a watch transition (Sol SF2).
    @ObservationIgnored private var lastObservedAccessibility: Bool?
    @ObservationIgnored private var confirming: Task<Void, Never>?
    /// The read of a steady grant under way. There is never a second one.
    @ObservationIgnored private(set) var steadyRead: Task<Void, Never>?
    /// Whether nothing has read since that one began.
    @ObservationIgnored private var steadyReadIsNewest = false
    /// The cause of the look asked for while that read was under way, which may have begun before the change.
    @ObservationIgnored private var askedMeanwhile: String?
    @ObservationIgnored private var subscribers: [UUID: AsyncStream<Transition>.Continuation] = [:]
    @ObservationIgnored private var sinks: Set<AnyCancellable> = []
    @ObservationIgnored private var tick: AnyCancellable?
    @ObservationIgnored private let diagLog = DiagLog(category: "PermissionWatch")

    init(
        permissions: AppPermissions,
        read: Read = .live,
        capture: Capture = .live,
        sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        trustChanged: @escaping () -> Void = { AccessibilityTrustGeneration.bump() }
    ) {
        self.permissions = permissions
        self.read = read
        self.capture = capture
        self.sleep = sleep
        self.trustChanged = trustChanged
        self.lastObservedAccessibility = permissions.accessibility.hasPermission
    }

    /// A stream of every transition from now on, for one owner.
    func transitions() -> AsyncStream<Transition> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: Transition.self)
        subscribers[id] = continuation
        continuation.onTermination = { @Sendable [weak self] _ in
            Task { @MainActor in self?.subscribers[id] = nil }
        }
        return stream
    }

    /// Where the reads are asked for from. Tests pass their own gate and centers.
    struct Triggers {
        var gate: IdleGate
        var interval: TimeInterval
        /// This process's own notifications: AccessibilityTrustSignal.lost and the app becoming active.
        var app: NotificationCenter
        /// macOS's: AccessibilityTrustSignal.systemListChanged.
        var system: NotificationCenter
        var settle: Duration

        static var live: Self {
            Self(
                gate: .shared,
                interval: PermissionWatch.interval,
                app: .default,
                system: DistributedNotificationCenter.default(),
                settle: AccessibilityTrustSignal.settle
            )
        }
    }

    /// Starts the triggers. Once; the app's only (never the settings process's).
    func start(_ triggers: Triggers = .live) {
        guard tick == nil else { return }
        if lastObservedAccessibility == nil {
            lastObservedAccessibility = permissions?.accessibility.hasPermission
        }
        tick = triggers.gate.repeating(
            every: triggers.interval,
            tolerance: triggers.interval / 5,
            onResume: { [weak self] in self?.readNow(screenRecordingWhileUngranted: true, cause: "resume") },
            tick: { [weak self] in self?.readNow(screenRecordingWhileUngranted: false, cause: "tick") }
        )
        let settleMilliseconds = Int(triggers.settle / .milliseconds(1))
        triggers.system.publisher(for: AccessibilityTrustSignal.systemListChanged)
            .debounce(for: .milliseconds(settleMilliseconds), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.readNow(screenRecordingWhileUngranted: false, cause: "the Accessibility list changed") }
            .store(in: &sinks)
        triggers.app.publisher(for: AccessibilityTrustSignal.lost)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.readNow(screenRecordingWhileUngranted: false, cause: "a tap was disabled") }
            .store(in: &sinks)
        triggers.app.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.readNow(screenRecordingWhileUngranted: true, cause: "activation") }
            .store(in: &sinks)
    }

    /// Sends the person's refusal of a capture to this watch: ThawCapture's, and MenuBarModel's through ThawCapture.
    func hearCaptureRefusals() {
        ScreenCapture.onCaptureDeclined = { [weak self] in
            Task { @MainActor in self?.captureDeclined() }
        }
        Bridging.onCaptureFailure = { ScreenCapture.noteCaptureFailure($0) }
    }

    /// Reads now: Accessibility always, Screen Recording while granted or when screenRecordingWhileUngranted.
    func readNow(screenRecordingWhileUngranted: Bool, cause: String) {
        guard let permissions else { return }
        readAccessibility(permissions.accessibility, cause: cause)
        guard permissions.screenRecording.hasPermission || screenRecordingWhileUngranted else { return }
        look(at: permissions.screenRecording, cause: cause)
    }

    /// A capture failed with the person's refusal of Screen Recording.
    func captureDeclined() {
        guard let screenRecording = permissions?.screenRecording, screenRecording.hasPermission else { return }
        screenRecordingLost(screenRecording, cause: "a capture was refused")
    }

    private func readAccessibility(_ accessibility: Permission, cause: String) {
        let trusted = read.accessibility()
        let previous = lastObservedAccessibility ?? accessibility.hasPermission
        lastObservedAccessibility = trusted
        guard trusted != previous else {
            if accessibility.hasPermission != trusted {
                accessibility.adopt(trusted)
            }
            accessibilityRead?(trusted, false)
            return
        }
        // Before anything hears of it: a bar read the transition overlapped no longer counts as steady.
        trustChanged()
        accessibility.adopt(trusted)
        if trusted {
            lostWhileRunning.remove(.accessibility)
        } else {
            lostWhileRunning.insert(.accessibility)
        }
        diagLog.warning("Accessibility \(trusted ? "is back" : "is off") (\(cause))")
        accessibilityRead?(trusted, true)
        publish(Transition(grant: .accessibility, granted: trusted))
    }

    /// Granted, and read true last time: a read that is true again changes nothing.
    private func isSteady(_ screenRecording: Permission) -> Bool {
        screenRecording.hasPermission && lastPreflight == true
    }

    private func look(at screenRecording: Permission, cause: String) {
        guard isSteady(screenRecording), let steadyPreflight = read.steadyPreflight else {
            readScreenRecording(screenRecording, cause: cause)
            return
        }
        guard steadyRead == nil else {
            askedMeanwhile = askedMeanwhile ?? cause
            return
        }
        steadyReadIsNewest = true
        // Weak: a slow read doesn't keep a watch that is gone.
        steadyRead = Task { [weak self] in
            let granted = await steadyPreflight()
            self?.steadyReadEnded(granted, cause: cause)
        }
    }

    private func steadyReadEnded(_ granted: Bool, cause: String) {
        let asked = askedMeanwhile
        steadyRead = nil
        askedMeanwhile = nil
        guard let screenRecording = permissions?.screenRecording, screenRecording.hasPermission else {
            // Gone meanwhile, as when a capture was refused. This look was at a grant, so it can't bring one back; that it
            // read false still counts, or a grant the preflight lags behind would look revoked later.
            if !granted, steadyReadIsNewest { lastPreflight = false }
            return
        }
        if !granted || !isSteady(screenRecording) {
            readScreenRecording(screenRecording, cause: cause)
        } else if let asked {
            look(at: screenRecording, cause: asked)
        }
    }

    private func readScreenRecording(_ screenRecording: Permission, cause: String) {
        let preflight = read.screenRecordingPreflight()
        let previous = lastPreflight
        lastPreflight = preflight
        if preflight { capture.notePreflightSeenTrue() }
        if screenRecording.hasPermission {
            // Only a preflight that read true and now reads false can begin a revocation; a steady false never does.
            guard previous == true, !preflight, confirming == nil else { return }
            confirming = Task { [weak self] in await self?.confirmRevocation(cause: cause) }
        } else if preflight {
            screenRecording.adopt(true)
            capture.adoptCache(true)
            if lostWhileRunning.remove(.screenRecording) != nil { screenRecordingPendingRelaunch = true }
            diagLog.info("Screen Recording is back (\(cause))")
            publish(Transition(grant: .screenRecording, granted: true))
        }
    }

    private func confirmRevocation(cause: String) async {
        defer { confirming = nil }
        await sleep(Self.confirmDelay)
        let preflight = read.screenRecordingPreflight()
        lastPreflight = preflight
        guard !preflight, let screenRecording = permissions?.screenRecording, screenRecording.hasPermission else { return }
        screenRecordingLost(screenRecording, cause: "\(cause), confirmed")
    }

    private func screenRecordingLost(_ screenRecording: Permission, cause: String) {
        screenRecording.adopt(false)
        capture.adoptCache(false)
        capture.retireAll()
        lostWhileRunning.insert(.screenRecording)
        screenRecordingPendingRelaunch = false
        diagLog.warning("Screen Recording is off (\(cause)): captures stop")
        publish(Transition(grant: .screenRecording, granted: false))
    }

    private func publish(_ transition: Transition) {
        for continuation in subscribers.values {
            continuation.yield(transition)
        }
    }

    /// Waits for a revocation's confirmation, if one is under way. Tests only.
    func confirmationFinished() async {
        await confirming?.value
    }
}
