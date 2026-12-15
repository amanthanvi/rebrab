//
//  ScreenCapture+Revocation.swift
//  Project: Rebrab
//
//  Copyright (C) 2026 Rebrab contributors
//  Licensed under the GNU GPLv3

import CoreGraphics
import Foundation
import os.lock
import ScreenCaptureKit

/// Screen Recording turned off while the app runs (ONB-016). A capture asked for after that can raise macOS's prompt,
/// so the grant has to stop admitting captures as soon as the revocation shows, and nothing may guess one either:
///
/// - The app's watcher adopts what it read (adoptCachedScreenRecordingPermission): no read, no log here.
/// - A ticket refuses when this process has read the preflight true before and reads it false now. A grant only the
///   ScreenCaptureKit probe established, while the preflight still lags it, never saw a true preflight, so it isn't
///   refused.
/// - A capture that fails with the person's refusal (SCStreamError.userDeclined) marks the grant lost and tells the app.
///   No other failure does.
public extension ScreenCapture {
    /// Sets the cached grant to the app watcher's verdict, with no system read and no log.
    static func adoptCachedScreenRecordingPermission(_ granted: Bool) {
        cachedPermissionResult.withLock { $0 = granted }
    }

    /// The Screen Recording preflight, read live: never a prompt. A true read is remembered (preflightSeenTrue).
    static func preflightScreenRecording() -> Bool {
        let granted = preflightOverride?() ?? CGPreflightScreenCaptureAccess()
        if granted { preflightSeenTrue.withLock { $0 = true } }
        return granted
    }

    /// Notes that the app's own preflight read came back true, as preflightScreenRecording() does.
    static func notePreflightSeenTrue() {
        preflightSeenTrue.withLock { $0 = true }
    }

    /// Stops every capture stream at once, after a confirmed revocation, instead of through their idle leases, and closes
    /// the capture helper's session (retireForRevocation).
    static func retireAllForRevocation() {
        diagLog.info("Screen Recording revoked: retiring every capture stream")
        let retire = retireForRevocation
        Task { await retire() }
    }

    /// What a revocation retires: every strip session and the helper's session. Tests record instead.
    nonisolated(unsafe) static var retireForRevocation: @Sendable () async -> Void = {
        await DisplayStripCaptureSession.shared.retireBeforeVisibilityGeneration(.max, reason: "Screen Recording revoked")
        await MenuBarCaptureServiceClient.shared.closeForRevocation()
    }

    /// Told, on any thread, when a capture failed with the person's refusal. The app sets it.
    nonisolated(unsafe) static var onCaptureDeclined: (@Sendable () -> Void)?

    /// Whether a capture failure is the person's refusal of Screen Recording: SCStreamError.userDeclined and nothing else.
    static func isUserDeclined(_ error: any Error) -> Bool {
        let error = error as NSError
        return error.domain == SCStreamErrorDomain && error.code == SCStreamError.Code.userDeclined.rawValue
    }

    /// A capture failed. Only the person's refusal marks the grant lost (adopted false) and tells the app; any other
    /// failure, of ScreenCaptureKit or of the shareable content, changes nothing. A context logs the failure first.
    static func noteCaptureFailure(_ error: any Error, _ context: String? = nil) {
        if let context { diagLog.error("\(context): \(error)") }
        guard isUserDeclined(error) else { return }
        diagLog.warning("A capture failed with the Screen Recording refusal: the grant counts as lost")
        adoptCachedScreenRecordingPermission(false)
        onCaptureDeclined?()
    }
}

extension ScreenCapture {
    /// Whether this process has read the preflight true.
    static let preflightSeenTrue = OSAllocatedUnfairLock(initialState: false)

    /// Tests: stands in for CGPreflightScreenCaptureAccess.
    @TaskLocal static var preflightOverride: (@Sendable () -> Bool)?

    /// Whether the preflight read true in this process and reads false now: a revocation, which a ticket refuses.
    static var isRevokedSincePreflightSeen: Bool {
        preflightSeenTrue.withLock { $0 } && !preflightScreenRecording()
    }

    /// Tests: forgets that the preflight was ever seen true.
    static func forgetPreflightSeenForTesting() {
        preflightSeenTrue.withLock { $0 = false }
    }
}
