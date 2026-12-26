//
//  ScreenCapture.swift
//  Project: Thaw
//
//  Copyright (Thaw) © 2026 Toni Förster
//  Licensed under the GNU GPLv3

import Foundation
import MenuBarModel
import os.lock
@_exported import ThawConcurrency

/// A struct, not a bare function: a lock of a function type reabstracts it on every withLock and writes it back in one
/// more pair of thunks, so each read would deepen the next call (#523).
struct ProbeLoggingProvider: Sendable {
    let isEnabled: @Sendable () -> Bool
}

/// A namespace for screen capture operations.
public enum ScreenCapture {
    static let diagLog = DiagLog(category: "ScreenCapture")
    static let cachedPermissionResult = OSAllocatedUnfairLock<Bool?>(initialState: nil)
    static let probeLoggingProvider = OSAllocatedUnfairLock<ProbeLoggingProvider>(initialState: ProbeLoggingProvider { false })

    /// Registers a live predicate for diagnostic probe logging.
    public static func setProbeLoggingEnabled(_ f: @escaping @Sendable () -> Bool) {
        probeLoggingProvider.withLock { $0 = ProbeLoggingProvider(isEnabled: f) }
    }

    static func isProbeLoggingEnabled() -> Bool {
        probeLoggingProvider.withLock { $0.isEnabled() }
    }
}

public extension ScreenCapture {
    /// Set once at launch before capture to safely route through MenuBarCaptureService.
    /// The helper leaves this off so its own captures stay in-process.
    static nonisolated(unsafe) var routesThroughCaptureService = false
}

public extension ScreenCapture {
    /// Whether a capture asked for now would run. With no Thaw surface open, or without Screen Recording, it is refused,
    /// which is not a failed read.
    static var acceptsCaptures: Bool {
        captureUITicket() != nil
    }

    /// Call synchronously whenever the set of visible capture consumers changes.
    /// Closing the final UI invalidates queued requests before stream cleanup runs.
    static func setCaptureUIActive(_ active: Bool) {
        let ticket = captureUIState.withLock { state -> UInt64? in
            guard state.uiActive != active else { return nil }
            state.setActive(active)
            return state.generation
        }
        guard let ticket else { return }
        diagLog.info("CaptureUI: active=\(active) generation=\(ticket)")
        if !active {
            Task {
                await DisplayStripCaptureSession.shared.retireBeforeVisibilityGeneration(ticket)
                await MenuBarCaptureServiceClient.shared.closeForHiddenUI(generation: ticket)
            }
        }
    }
}

extension ScreenCapture {
    /// Tests bind their own, so closing the UI there doesn't reach another test's captures. A detached task doesn't
    /// inherit that: it sees the app's own state.
    @TaskLocal static var captureUIState = OSAllocatedUnfairLock(initialState: CaptureUIState())

    /// Set by tests to report the Screen Recording grant missing or present.
    @TaskLocal static var screenRecordingGrantOverride: Bool?

    /// Whether tickets wait for the Screen Recording grant. On, the default, in the app. The capture helper turns it off
    /// at launch: it captures only on the app's request, which the app's own ticket already gated, and its own preflight
    /// isn't relied on to match the app's.
    public nonisolated(unsafe) static var ticketsNeedScreenRecording = true

    /// Whether Screen Recording is granted, read by preflight only (`CGPreflightScreenCaptureAccess`, cached): never a
    /// ScreenCaptureKit probe or a capture, so the read itself can't raise a prompt.
    static var isScreenRecordingGranted: Bool {
        screenRecordingGrantOverride ?? hasCachedScreenRecordingPermission
    }

    /// Whether the grant lets a ticket through: always when tickets don't wait for it, and never while captures are
    /// refused for testing (CaptureRefusal), which reads as the grant missing, or after a revocation this process saw
    /// (isRevokedSincePreflightSeen, a live preflight read).
    private static var grantAdmitsCapture: Bool {
        guard !CaptureRefusal.isOn, grantAdmits(needsGrant: ticketsNeedScreenRecording, granted: isScreenRecordingGranted) else { return false }
        return !ticketsNeedScreenRecording || !isRevokedSincePreflightSeen
    }

    static func grantAdmits(needsGrant: Bool, granted: Bool) -> Bool {
        !needsGrant || granted
    }

    /// The ticket every capture takes first (#201). None without Screen Recording: a capture of other apps' windows, the
    /// display strip, the wallpaper or the menu bar can raise macOS's Screen Recording prompt, and a panel the person
    /// opened only to find or click an item must never do that. The features fall back to how they look with no capture.
    /// With no UI open there is none either, whatever the grant, so the grant isn't read: once it's given, macOS checks the
    /// app's signature again at every read, which takes about 12 ms.
    static func captureUITicket() -> UInt64? {
        guard !CaptureRefusal.refuses("capture ticket"), captureUIState.withLock({ $0.isCapturing }), grantAdmitsCapture else { return nil }
        return captureUIState.withLock { $0.ticket }
    }

    /// Whether a ticket still admits its capture: the same UI generation, and Screen Recording still granted.
    static func isCaptureUITicketCurrent(_ ticket: UInt64) -> Bool {
        grantAdmitsCapture && captureUIState.withLock { $0.accepts(ticket) }
    }

    static func isCaptureUIClosed(at generation: UInt64) -> Bool {
        captureUIState.withLock { !$0.isCapturing && $0.generation == generation }
    }

    /// Borrows a ticket with no UI open so the Clock bridge can capture a reveal mask without exposing the reveal.
    /// Does not retire strip sessions or close the helper; this is a one-shot lease, not a UI transition.
    public static func withOneshotCaptureTicket<T: Sendable>(_ body: @Sendable () async -> T) async -> T {
        captureUIState.withLock { $0.beginOneshot() }
        let result = await body()
        captureUIState.withLock { $0.endOneshot() }
        return result
    }
}

struct CaptureUIState {
    /// Whether an actual Thaw surface is open and consuming capture.
    private(set) var uiActive = true

    /// Number of one-shot captures borrowing a ticket while no UI is open.
    private(set) var oneshotLeases = 0

    private(set) var generation: UInt64 = 0

    var isCapturing: Bool {
        uiActive || oneshotLeases > 0
    }

    var ticket: UInt64? {
        isCapturing ? generation : nil
    }

    mutating func setActive(_ value: Bool) {
        guard uiActive != value else { return }
        let wasCapturing = isCapturing
        uiActive = value
        if isCapturing != wasCapturing {
            generation &+= 1
        }
    }

    mutating func beginOneshot() {
        oneshotLeases += 1
        if oneshotLeases == 1, !uiActive {
            generation &+= 1
        }
    }

    mutating func endOneshot() {
        oneshotLeases = max(0, oneshotLeases - 1)
        if oneshotLeases == 0, !uiActive {
            generation &+= 1
        }
    }

    func accepts(_ ticket: UInt64) -> Bool {
        isCapturing && generation == ticket
    }
}
